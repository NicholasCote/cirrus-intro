"""CIRRUS workshop `learn` mode: a lesson beside a real terminal.

A lesson is a Markdown file or a Jupyter notebook -- the workshop material is
notebooks, and they are rendered as they are, with no conversion step and no
second edition to keep in step (see notebook_to_markdown).

One page, served through OOD's /rnode/ proxy, which strips the prefix -- so
every URL the page uses is relative, and the page itself never navigates below
the root (lessons are chosen with the URL fragment, not the path).

  GET  /                 the page
  GET  static/...        its assets, xterm.js included (vendored at build time)
  GET  api/lessons       [{name, title}], start page first, then by number
  GET  api/lesson?name=  one lesson as sanitized HTML
  GET  api/file?path=    a file a lesson links to or embeds, inside the lesson dir
  GET  api/check?lab=N   `cirrus-check N`, streamed as it runs
  WS   ws/term           the session's terminal

There is exactly one terminal per session. It outlives the websocket, so a page
reload reattaches to the same shell and replays the recent output instead of
starting a new one.

Environment, all inherited from the entrypoint's bootstrap:
  CIRRUS_LEARN_DIR   where the lessons are   (default: CIRRUS_WORKDIR)
  CIRRUS_WORKDIR     the terminal's cwd
  CIRRUS_START_PAGE  the start page          (default: README.md)
  SHELL              the terminal's shell, run as a login shell
"""

from __future__ import annotations

import asyncio
import contextlib
import fcntl
import html
import json
import os
import pty
import re
import signal
import struct
import termios
import unicodedata
import warnings
from pathlib import Path
from urllib.parse import quote, unquote, urlsplit

import nh3
from fastapi import FastAPI, HTTPException, Query, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from fastapi.staticfiles import StaticFiles
from markdown_it import MarkdownIt
from markdown_it.token import Token

HERE = Path(__file__).resolve().parent
WORKDIR = Path(os.environ.get("CIRRUS_WORKDIR") or os.path.expanduser("~/cirrus-intro"))
LEARN_DIR = Path(os.environ.get("CIRRUS_LEARN_DIR") or WORKDIR)
START_PAGE = os.environ.get("CIRRUS_START_PAGE") or "README.md"
SHELL = os.environ.get("SHELL") or "/bin/bash"

# How much terminal output is kept for a reattaching page. Enough for a few
# screens of kubectl output; small enough that a reload is instant.
SCROLLBACK_BYTES = 256 * 1024

@contextlib.asynccontextmanager
async def lifespan(_app):
    yield
    TERM.stop()


app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)


# ===========================================================================
# Lessons
# ===========================================================================

# A numbered lesson: "01-containers.ipynb", "3_helm.md". The number orders
# them, compared as a number so that 10 follows 9.
LESSON_RE = re.compile(r"^(\d+)[-_][^/]*\.(?:md|ipynb)$")
FENCE_RE = re.compile(r"^\s{0,3}(`{3,}|~{3,})")
HEADING_RE = re.compile(r"^#\s+(.*?)\s*#*\s*$")


def lesson_names() -> list[str]:
    """Start page first, then the numbered lessons in numeric order."""
    try:
        entries = os.listdir(LEARN_DIR)
    except OSError:
        return []
    found = {
        name: int(m.group(1))
        for name in entries
        if (m := LESSON_RE.match(name)) and (LEARN_DIR / name).is_file()
    }
    # A lesson present as both 01-x.md and 01-x.ipynb is listed once, as the
    # .md: a Markdown file next to a notebook was written for this on purpose.
    for name in list(found):
        if name.endswith(".ipynb") and name[: -len(".ipynb")] + ".md" in found:
            del found[name]
    names = [name for _, name in sorted((n, name) for name, n in found.items())]
    if (LEARN_DIR / START_PAGE).is_file() and START_PAGE not in names:
        names.insert(0, START_PAGE)
    return names


def title_of(path: Path) -> str:
    """The first level-one heading, as cirrus-intro reads it -- in a notebook,
    from its markdown cells -- except that a `# comment` inside a fenced block
    or a code cell is not taken for one."""
    try:
        if path.suffix == ".ipynb":
            nb = json.loads(path.read_text(encoding="utf-8"))
            text = "\n\n".join(
                cell_source(c) for c in nb.get("cells", []) if c.get("cell_type") == "markdown"
            )
        else:
            text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError, ValueError):
        return path.stem
    fence = None
    for line in text.splitlines():
        m = FENCE_RE.match(line)
        if m:
            marker = m.group(1)
            if fence is None:
                fence = marker
            elif marker[0] == fence[0] and len(marker) >= len(fence):
                fence = None
            continue
        if fence is None and (h := HEADING_RE.match(line)):
            return h.group(1)
    return path.stem


# ---------------------------------------------------------------------------
# Notebooks, as Markdown. Markdown cells go through unchanged; code cells
# become fenced blocks, so they get the same buttons as a lesson written in
# Markdown:
#
#   %%bash cell                  ```bash         Run + Copy
#   %%bash cell, `# norun` line  ```bash norun   Copy only
#   cell of `!command` lines     ```bash         Run + Copy, with the ! removed
#   the notebook's setup cell    ```bash         Run + Copy: the same setup, as shell
#   any other code cell          ```python       Copy, marked "run in JupyterLab"
#
# Outputs are not shown: the terminal shows the real ones, and the workshop
# notebooks are committed without any.
# ---------------------------------------------------------------------------

BASH_MAGIC_RE = re.compile(r"^%%(?:bash|sh)\b")
# The workshop notebooks open with a Python cell that moves into the lesson's
# directory -- $CIRRUS_WORKDIR or a subdirectory of it -- and sets $IMG, both
# of which the %%bash cells after it rely on. In the kernel, every %%bash cell
# inherits that; in learn mode's terminal nothing would, so the cell is shown
# as the shell that does the same thing.
SETUP_SUBDIR_RE = re.compile(r"""^\s*here\s*=\s*workdir\s*/\s*['"]([\w.-]+)['"]""", re.M)
SETUP_CHDIR_RE = re.compile(r"os\.chdir\(\s*(here|workdir)\s*\)")
NORUN_RE = re.compile(r"^#\s*norun\s*$", re.I)


def cell_source(cell: dict) -> str:
    src = cell.get("source", "")
    return "".join(src) if isinstance(src, list) else str(src)


def fenced(info: str, body: str) -> str:
    # A fence longer than any run of backticks in the body, so a cell that
    # itself contains ``` cannot close its own block early.
    longest = max((len(r) for r in re.findall(r"`+", body)), default=0)
    fence = "`" * max(3, longest + 1)
    return f"{fence}{info}\n{body}\n{fence}"


def setup_cell(src: str) -> str | None:
    """The shell equivalent of a workshop notebook's setup cell, or None."""
    chdir = SETUP_CHDIR_RE.search(src)
    if not chdir or "CIRRUS_WORKDIR" not in src:
        return None
    sub = SETUP_SUBDIR_RE.search(src)
    target = f'"$CIRRUS_WORKDIR/{sub.group(1)}"' if chdir.group(1) == "here" and sub else '"$CIRRUS_WORKDIR"'
    lines = [
        "# Set up this lesson: the notebook's first cell, as shell",
        f"mkdir -p {target} && cd {target}",
    ]
    if "IMG" in src:
        lines += [
            "export IMG=\"${IMG:-$(kubectl get pod \"$(hostname)\" -o jsonpath='{.spec.containers[0].image}')}\"",
            'echo "IMG=$IMG"',
        ]
    return fenced("bash", "\n".join(lines))


def code_cell(src: str, kernel_lang: str) -> str:
    if kernel_lang == "python" and (setup := setup_cell(src)):
        return setup
    lines = src.rstrip().split("\n")
    if BASH_MAGIC_RE.match(lines[0].strip()):
        body = lines[1:]
    else:
        code = [l for l in lines if l.strip() and not l.lstrip().startswith("#")]
        if code and all(l.lstrip().startswith("!") for l in code):
            body = [l.replace("!", "", 1) if l.lstrip().startswith("!") else l for l in lines]
        else:
            return fenced(f"{kernel_lang} notebook", "\n".join(lines))
    while body and not body[0].strip():
        body.pop(0)
    info = "bash"
    if body and NORUN_RE.match(body[0].strip()):
        info = "bash norun"
        body.pop(0)
    return fenced(info, "\n".join(body))


def notebook_to_markdown(nb: dict) -> str:
    meta = nb.get("metadata", {})
    kernel_lang = (
        meta.get("kernelspec", {}).get("language")
        or meta.get("language_info", {}).get("name")
        or "python"
    ).lower()
    parts = []
    for cell in nb.get("cells", []):
        src = cell_source(cell)
        if not src.strip():
            continue
        if cell.get("cell_type") == "markdown":
            parts.append(src.rstrip())
        elif cell.get("cell_type") == "code":
            parts.append(code_cell(src, kernel_lang))
        # raw cells are for nbconvert, not for reading
    return "\n\n".join(parts) + "\n"


def lesson_markdown(path: Path) -> str:
    text = path.read_text(encoding="utf-8")
    if path.suffix == ".ipynb":
        return notebook_to_markdown(json.loads(text))
    return text


# ---------------------------------------------------------------------------
# Rendering. Two conventions on top of plain Markdown, chosen so a lesson still
# reads normally on GitHub:
#
#   ```bash          Run + Copy
#   ```bash norun    Copy only (watches, interactive shells, <placeholders>)
#   :::check N       a Check button that runs `cirrus-check N`
#
# A bash block with a <placeholder> in it is Copy only even without `norun`:
# run as written it is a syntax error, never what the lesson meant. Every other
# code block gets Copy. The buttons themselves are added by the
# page; the server only marks the blocks, with classes the sanitizer allows.
# ---------------------------------------------------------------------------

CHECK_RE = re.compile(r"^:::check\s+(\d+)\s*$")
PLACEHOLDER_RE = re.compile(r"<[A-Za-z][\w.-]*>")
SCHEME_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9+.-]*:")


def slugify(text: str) -> str:
    """GitHub's heading anchors: lowercase, punctuation dropped, spaces to -."""
    text = unicodedata.normalize("NFKC", text).lower()
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", "-")


def render_fence(self, tokens, idx, options, env) -> str:
    tok = tokens[idx]
    info = tok.info.strip().split()
    lang = info[0].lower() if info else ""
    flags = {f.lower() for f in info[1:]}
    if lang == "bash":
        # Not inside a heredoc, where <tag> is just text being written out.
        placeholder = "<<" not in tok.content and PLACEHOLDER_RE.search(tok.content)
        kind = "cirrus-norun" if ("norun" in flags or placeholder) else "cirrus-run"
    elif "notebook" in flags:
        kind = "cirrus-copy cirrus-nbonly"
    else:
        kind = "cirrus-copy"
    label = f' data-lang="{html.escape(lang)}"' if lang else ""
    return (
        f'<pre class="cirrus-code {kind}"{label}>'
        f"<code>{html.escape(tok.content)}</code></pre>\n"
    )


def rewrite_url(href: str, current: str, lessons: set[str], *, embed: bool) -> tuple[str, bool]:
    """Map a URL in a lesson to one that works in the app.

    Returns (url, external). Links between lessons become fragments the page
    routes on, so navigation stays in the app. A link to 01-x.ipynb reaches the
    lesson listed as 01-x.md and the other way round. Other relative paths are
    served from the lesson directory by api/file.
    """
    if not href or href.startswith("//") or SCHEME_RE.match(href):
        return href, True
    parts = urlsplit(href)
    path, frag = unquote(parts.path), parts.fragment
    if not path:
        # In-page anchor: keep the lesson, add the anchor.
        return f"#lesson={quote(current)}&at={quote(frag)}", False
    rel = os.path.normpath(path).lstrip("/")
    if not embed:
        stem, ext = os.path.splitext(rel)
        alt = {".ipynb": ".md", ".md": ".ipynb"}.get(ext)
        for candidate in (rel, stem + alt if alt else None):
            if candidate in lessons:
                url = f"#lesson={quote(candidate)}"
                return (url + f"&at={quote(frag)}" if frag else url), False
    return f"api/file?path={quote(rel)}", not embed


def core_rewrite(state) -> None:
    lessons = state.env["lessons"]
    current = state.env["current"]
    used_ids: dict[str, int] = {}
    tokens = state.tokens
    out: list[Token] = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]

        # :::check N, alone in its paragraph -> the placeholder the page decorates.
        if (
            tok.type == "paragraph_open"
            and i + 2 < len(tokens)
            and tokens[i + 1].type == "inline"
            and tokens[i + 2].type == "paragraph_close"
            and (m := CHECK_RE.match(tokens[i + 1].content.strip()))
        ):
            block = Token("html_block", "", 0)
            lab = int(m.group(1))
            block.content = f'<div class="cirrus-check" data-lab="{lab}"></div>\n'
            out.append(block)
            i += 3
            continue

        # GitHub-style ids, so "#some-heading" links keep working.
        if tok.type == "heading_open" and i + 1 < len(tokens):
            slug = slugify(tokens[i + 1].content)
            n = used_ids.get(slug, 0)
            used_ids[slug] = n + 1
            tok.attrSet("id", slug if n == 0 else f"{slug}-{n}")

        if tok.type == "inline" and tok.children:
            for child in tok.children:
                if child.type == "link_open":
                    url, external = rewrite_url(
                        child.attrGet("href") or "", current, lessons, embed=False
                    )
                    child.attrSet("href", url)
                    if external:
                        child.attrSet("target", "_blank")
                elif child.type == "image":
                    url, _ = rewrite_url(
                        child.attrGet("src") or "", current, lessons, embed=True
                    )
                    child.attrSet("src", url)
        out.append(tok)
        i += 1
    state.tokens = out


md = MarkdownIt("commonmark").enable(["table", "strikethrough"])
md.add_render_rule("fence", render_fence)
md.add_render_rule("code_block", render_fence)
md.core.ruler.push("cirrus_rewrite", core_rewrite)

SANITIZE = dict(
    tags=nh3.ALLOWED_TAGS,
    attributes={
        **{f"h{n}": {"id"} for n in range(1, 7)},
        "a": {"href", "title", "target"},
        "img": {"src", "alt", "title", "width", "height"},
        "pre": {"data-lang"},
        "div": {"data-lab"},
        "ol": {"start"},
        "td": {"align"},
        "th": {"align"},
    },
    allowed_classes={
        "pre": {"cirrus-code", "cirrus-run", "cirrus-norun", "cirrus-copy", "cirrus-nbonly"},
        "div": {"cirrus-check"},
    },
    url_schemes={"http", "https", "mailto"},
    link_rel="noopener noreferrer",
)


def render_lesson(name: str) -> str:
    text = lesson_markdown(LEARN_DIR / name)
    raw = md.render(text, {"lessons": set(lesson_names()), "current": name})
    return nh3.clean(raw, **SANITIZE)


# ===========================================================================
# Terminal: one pty per session, shared by every connected page.
# ===========================================================================


class Terminal:
    def __init__(self) -> None:
        self.pid: int | None = None
        self.fd: int | None = None
        self.scrollback = bytearray()
        self.clients: set[asyncio.Queue] = set()
        self.pending = bytearray()  # input waiting for the pty to accept it
        self.size = (24, 80)

    @property
    def alive(self) -> bool:
        return self.fd is not None

    def start(self) -> None:
        if self.alive:
            return
        with warnings.catch_warnings():
            # "multi-threaded, use of fork() may lead to deadlocks": the child
            # only execs, so there is nothing for it to deadlock on.
            warnings.simplefilter("ignore", DeprecationWarning)
            pid, fd = pty.fork()
        if pid == 0:  # child
            try:
                try:
                    os.chdir(WORKDIR)
                except OSError:
                    os.chdir(os.path.expanduser("~"))
                env = dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor")
                # A login shell, so /etc/profile.d/cirrus.sh and the kubeconfig
                # guard apply exactly as they do in the other editors' terminals.
                os.execvpe(SHELL, [SHELL, "-l"], env)
            except Exception as exc:  # noqa: BLE001 -- nothing to return to
                os.write(2, f"cirrus-learn: cannot start {SHELL}: {exc}\r\n".encode())
            finally:
                os._exit(127)
        self.pid, self.fd = pid, fd
        os.set_blocking(fd, False)
        self.resize(*self.size)
        asyncio.get_running_loop().add_reader(fd, self._on_output)

    def _on_output(self) -> None:
        try:
            data = os.read(self.fd, 65536)
        except BlockingIOError:
            return
        except OSError:  # EIO: the shell has gone, and the pty with it
            data = b""
        if not data:
            self._on_exit()
            return
        self._emit(data)

    def _emit(self, data: bytes) -> None:
        self.scrollback += data
        if len(self.scrollback) > SCROLLBACK_BYTES:
            # Cut at a line boundary so the replay does not start mid-escape.
            cut = len(self.scrollback) - SCROLLBACK_BYTES
            nl = self.scrollback.find(b"\n", cut)
            del self.scrollback[: (nl + 1 if nl != -1 else cut)]
        for q in self.clients:
            q.put_nowait(data)

    def _on_exit(self) -> None:
        loop = asyncio.get_running_loop()
        loop.remove_reader(self.fd)
        loop.remove_writer(self.fd)
        try:
            os.close(self.fd)
        except OSError:
            pass
        try:
            if os.waitpid(self.pid, os.WNOHANG) == (0, 0):
                # The pty closed under a shell that is still running: end it.
                os.kill(self.pid, signal.SIGKILL)
                os.waitpid(self.pid, 0)
        except (ChildProcessError, ProcessLookupError):
            pass
        self.fd = self.pid = None
        self.pending.clear()
        self._emit(b"\r\n\x1b[2m[shell exited -- press Enter for a new one]\x1b[0m\r\n")

    def write(self, data: bytes) -> None:
        if not self.alive:
            # Any key after an exit starts a new shell; the key itself is dropped.
            self.start()
            return
        self.pending += data
        self._flush()

    def _flush(self) -> None:
        loop = asyncio.get_running_loop()
        while self.pending and self.fd is not None:
            try:
                n = os.write(self.fd, self.pending)
            except BlockingIOError:
                loop.add_writer(self.fd, self._flush)
                return
            except OSError:
                self.pending.clear()
                break
            del self.pending[:n]
        if self.fd is not None:
            loop.remove_writer(self.fd)

    def resize(self, rows: int, cols: int) -> None:
        rows, cols = max(2, min(rows, 1000)), max(10, min(cols, 1000))
        self.size = (rows, cols)
        if self.fd is not None:
            # The kernel sends SIGWINCH to the foreground process group.
            fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def stop(self) -> None:
        if self.pid is not None:
            try:
                os.kill(self.pid, signal.SIGHUP)
            except ProcessLookupError:
                pass


TERM = Terminal()


@app.websocket("/ws/term")
async def ws_term(ws: WebSocket) -> None:
    await ws.accept()
    TERM.start()
    queue: asyncio.Queue = asyncio.Queue()
    # Replay first, then live output, through the same queue so nothing is
    # duplicated or lost between the two.
    if TERM.scrollback:
        queue.put_nowait(bytes(TERM.scrollback))
    TERM.clients.add(queue)

    async def sender() -> None:
        while True:
            data = await queue.get()
            # Coalesce whatever else is already waiting into one frame.
            while not queue.empty():
                data += queue.get_nowait()
            await ws.send_bytes(data)

    send_task = asyncio.create_task(sender())
    try:
        while True:
            msg = await ws.receive_json()
            kind = msg.get("type")
            if kind == "input" and isinstance(msg.get("data"), str):
                TERM.write(msg["data"].encode("utf-8", "surrogateescape"))
            elif kind == "resize":
                try:
                    TERM.resize(int(msg["rows"]), int(msg["cols"]))
                except (KeyError, TypeError, ValueError):
                    pass
    except (WebSocketDisconnect, RuntimeError, ValueError):
        pass
    finally:
        TERM.clients.discard(queue)
        send_task.cancel()


# ===========================================================================
# HTTP
# ===========================================================================


@app.get("/api/lessons")
def api_lessons() -> JSONResponse:
    return JSONResponse(
        {
            "start": START_PAGE,
            "lessons": [{"name": n, "title": title_of(LEARN_DIR / n)} for n in lesson_names()],
        }
    )


@app.get("/api/lesson")
def api_lesson(name: str = Query(...)) -> JSONResponse:
    # Only names from the listing: no paths, so nothing outside LEARN_DIR.
    if name not in lesson_names():
        raise HTTPException(404, f"no lesson named {name!r}")
    try:
        body = render_lesson(name)
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise HTTPException(500, f"cannot read {name}: {exc}") from exc
    return JSONResponse({"name": name, "title": title_of(LEARN_DIR / name), "html": body})


@app.get("/api/file")
def api_file(path: str = Query(...)) -> FileResponse:
    root = LEARN_DIR.resolve()
    target = (root / path).resolve()
    if not target.is_relative_to(root) or not target.is_file():
        raise HTTPException(404, "not found")
    return FileResponse(target)


CHECK_EXIT = "__CIRRUS_CHECK_EXIT__"


@app.get("/api/check")
async def api_check(lab: int = Query(..., ge=0, le=9999)) -> StreamingResponse:
    """Run `cirrus-check <lab>` and stream its output.

    Streamed rather than returned at the end because the first kubectl call of
    a session may be a device-code sign-in, and that prompt has to be visible
    while it is waiting -- not after it has timed out. The last line is
    `__CIRRUS_CHECK_EXIT__=<rc>`.
    """

    async def run():
        proc = await asyncio.create_subprocess_exec(
            "cirrus-check",
            str(lab),
            stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            cwd=WORKDIR if WORKDIR.is_dir() else None,
        )
        try:
            while chunk := await proc.stdout.read(4096):
                yield chunk
            rc = await proc.wait()
            yield f"\n{CHECK_EXIT}={rc}\n".encode()
        finally:
            # The page went away mid-check: do not leave it running.
            if proc.returncode is None:
                proc.kill()
                await proc.wait()

    return StreamingResponse(
        run(),
        media_type="text/plain; charset=utf-8",
        headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
    )


@app.get("/")
def index() -> FileResponse:
    return FileResponse(HERE / "static" / "index.html", headers={"Cache-Control": "no-store"})


app.mount("/static", StaticFiles(directory=HERE / "static"), name="static")
