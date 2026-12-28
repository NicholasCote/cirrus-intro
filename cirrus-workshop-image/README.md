# CIRRUS workshop image

One container image behind the CIRRUS Workshop Open OnDemand app, in one of
three modes chosen on its form:

| form choice | entrypoint arg | server | OOD proxy |
| --- | --- | --- | --- |
| JupyterLab | `jupyter` | JupyterLab | `/node/` |
| VS Code | `code` | code-server | `/rnode/` |
| Learn (test) | `learn` | the lesson + terminal app in `learn/` | `/rnode/` |

It carries the Kubernetes tooling for the workshop labs, pre-pointed at the
`mlc1` cluster and the user's own `ood-<user>` namespace, using the Capsule OIDC
kubeconfig CIRRUS publishes, fetched fresh at every launch.

Published to `hub.k8s.ucar.edu/ncote/cirrus-workshop`.

## What is in it

Pinned as Docker `ARG`s — nothing is `latest`. The resolved set is written to
`/opt/cirrus/versions.txt` at build time; `cirrus-versions` prints it and
`cirrus-versions --check` re-runs every tool and diffs the reported version
against it.

| | version | why this one |
| --- | --- | --- |
| kubectl | v1.35.7 | Tracks the CIRRUS control plane minor (1.35.6) and never leads it. Bump *after* a cluster upgrade, not before. |
| kubelogin | v0.2.19 | **Azure/kubelogin**, the flavor the CIRRUS kubeconfig's `exec` block calls. Not `int128/kubelogin`. |
| helm | v3.21.4 | Helm 4 is out, but the workshop material and CIRRUS docs are written against 3. |
| argocd | v3.5.1 | Argo CD (GitOps). The `argo` CLI is a *different* project — Argo Workflows — and is not shipped; see below |
| stern | v1.34.0 | multi-pod log tailing |
| yq | v4.53.3 | mikefarah |
| code-server | 4.133.0 | with `redhat.vscode-yaml`, `ms-kubernetes-tools.vscode-kubernetes-tools`, `ms-python.python` and `ms-toolsai.jupyter` pre-installed from Open VSX |
| JupyterLab | 4.6.3 | plus `notebook`, `jupyterlab-git`, `ipykernel`, `pyyaml`, `kubernetes`, `requests` in `/opt/venv` |

Plus `git`, `curl`, `wget`, `jq`, `vim`, `nano`, `less`, `bash-completion`,
`openssh-client`, `unzip`, `tree`, `rsync`.

Plus the workshop material itself, at `/opt/cirrus/content` — see *The
introduction material* below.

### What is deliberately not here

`kustomize`, `k9s` and `argo` (Argo Workflows) were dropped after the first OOD
trial. The labs are kubectl-centric, the CIRRUS clusters take plain manifests,
and k9s is a lot of interface for someone meeting Kubernetes for the first time.

That was also the largest security change available. From the Harbor SBOM, the
image's ~1270 vendored Go modules broke down as k9s 369, argocd 265, argo 243,
helm 102, kubectl 81, stern 72, kubelogin 72, kustomize 28, yq 27 — so those
three carried roughly **640 of them**. Dropping kustomize also removed the only
Critical in the scan: its newest release, v5.8.1, is built with Go 1.24.0 and
carries CVE-2025-68121 in the Go standard library, with no upstream rebuild
available.

Note that `kubectl` embeds kustomize anyway (`kubectl kustomize`, v5.7.1 in
kubectl v1.35.7), so nothing was actually lost there.

Adding `argo` back when workflows enter the curriculum is one `ARG`, one `RUN`
and one line in the versions block.

The Python layer is deliberately thin. This is a Kubernetes workshop, not a data
science environment; anyone who needs the scientific stack should build a venv
of their own under `$HOME`.

Completion for kubectl, helm, argocd and stern is generated at
build time into `/etc/bash_completion.d` and wired up by
`/etc/profile.d/cirrus.sh`, including the `k` alias (`complete -o default -F
__start_kubectl k`, so completion works on the alias and not just on the full
name).

### Why not a Jupyter Docker Stacks base

The stacks bake a `jovyan` user at uid 1000, a conda prefix owned by that uid,
and a `fix-permissions`/`start.sh` chain that assumes it can chown things at
startup. OOD runs this pod as the user's real NFS uid/gid with their GLADE home
mounted, so none of that applies and all of it can fail. A plain `ubuntu:24.04`
with a root-owned venv at `/opt/venv` has nothing to fix up.

## Environment

Everything is read from the environment with a default, so the image runs
standalone and the OOD pod spec overrides what it needs to. The `ENV` defaults
in the Dockerfile exist for local testing and CI only.

| variable | default | set by |
| --- | --- | --- |
| `CIRRUS_PORT` | `8080` | pod spec (matches the existing CIRRUS OOD apps' fixed containerPort) |
| `CIRRUS_BASE_URL` | `/` | pod spec / init container, for Jupyter |
| `KUBECONFIG` | `/tmp/cirrus/kube/config` | pod spec — the session's **working copy** |
| `CIRRUS_SESSION_KUBECONFIG` | `$KUBECONFIG` as the entrypoint resolved it | the entrypoint; terminals are held to it (see below) |
| `CIRRUS_KUBECONFIG_OVERRIDE` | unset | set in a shell to point `KUBECONFIG` at another cluster on purpose |
| `CIRRUS_KUBECONFIG_SRC` | searched: `~/.kube/cirrus-config`, `~/.kube/config`, then the session copy | set only to pin a file; skips the fetch |
| `CIRRUS_KUBECONFIG_URL` | `https://s3.k8s.ucar.edu:5443/cirrus-config/kubeconfig` | where the published kubeconfig is fetched from at launch; empty disables the fetch |
| `CIRRUS_PUBLISHED_KUBECONFIG` | `$CIRRUS_STATE_DIR/kube/cirrus-published.yaml` | where the fetch lands when `~/.kube` is not writable |
| `CIRRUS_NAMESPACE` | inferred, loudly | `submit.yml.erb`, as `ood-<%= user %>` |
| `CIRRUS_CONTEXT` | `mlc1` | override only to test another cluster |
| `CIRRUS_WORKDIR` | `$HOME/cirrus-intro` | the one workshop directory: material, and whatever the lessons have you write |
| `CIRRUS_PERSIST_DIR` | `$HOME/.cirrus` | settings that outlive the session; deliberately not inside `CIRRUS_WORKDIR` |
| `JUPYTER_CONFIG_DIR` | `$CIRRUS_PERSIST_DIR/jupyter` | not `$HOME/.jupyter`; see below |
| `CIRRUS_STATE_DIR` | `/tmp/cirrus` | root of all per-session state |
| `CIRRUS_JUPYTER_AUTH` | `none` | set to `token` to re-enable JupyterLab's own token |
| `CIRRUS_KUBELOGIN_LOGIN` | `devicecode` | Azure kubelogin `--login` method |
| `CIRRUS_KUBELOGIN_CACHE_DIR` | `$HOME/.kube/cache/kubelogin` | point at `/tmp` if writing to the shared home is a problem |
| `CIRRUS_TOKEN_CACHE` | `on` | `off` uses plain kubelogin — and then *every* kubectl call asks you to sign in |
| `CIRRUS_TOKEN_CACHE_DIR` | `$CIRRUS_STATE_DIR/kube/token-cache` | where the session's bearer token is cached |
| `CIRRUS_IDLE_TIMEOUT` | `3600` | seconds with no connection to `CIRRUS_PORT` before `cirrus-idle-watch` stops the server and the pod goes to Completed; `0` disables |
| `CIRRUS_KUBECTL_TIMEOUT` | `300s` | `cirrus-check`'s API timeout; long enough for a human to complete a device-code sign-in |
| `CIRRUS_EXTENSIONS_DIR` | `$CIRRUS_STATE_DIR/code-server/extensions` | |
| `CIRRUS_CONTENT_REPO` | unset | git repository the material is pulled from at startup; `submit.yml.erb` sets it |
| `CIRRUS_CONTENT_BRANCH` | `main` | branch of it to pull |
| `CIRRUS_START_PAGE` | `README.md` | the main page, relative to `CIRRUS_WORKDIR` |
| `CIRRUS_PULL_CONTENT` | `1` | `0` skips the pull and leaves `CIRRUS_WORKDIR` alone |
| `CIRRUS_LEARN_DIR` | `$CIRRUS_WORKDIR` | `learn` mode only: where the lessons (notebooks and Markdown) are read from. `/opt/cirrus/learn-demo` shows the demo lessons |
| `IMG` | unset | the session's own image, which the lessons deploy. The notebooks' setup cell works it out with kubectl when it is unset; `submit.yml.erb` sets it for `learn` mode |

`CIRRUS_KUBECONFIG_SRC` has no `ENV` default in the Dockerfile because it
depends on `$HOME`, which is only known at runtime; the scripts default it.

## OOD integration notes

**Port.** The existing CIRRUS OOD apps use a fixed `8080` containerPort exposed
as a NodePort, so `CIRRUS_PORT` normally does not need setting at all.

**Base URL, and the two proxies.** OnDemand ships both, and they are not
interchangeable:

* `/node/HOST/PORT/...` forwards the whole path, prefix included. The backend
  has to be told the prefix it lives under. That is what `CIRRUS_BASE_URL` is
  for, and Jupyter consumes it as `ServerApp.base_url`. As in
  `ondemand-jupyter-k8s-image`, the value is not knowable at submit time — an
  init container has to query the pod's `nodeName` and the service's `nodePort`
  and compute `/node/<host>/<nodePort>/`.
* `/rnode/HOST/PORT/...` strips the prefix. **code-server needs this one.** It
  has no base-path setting for itself: it emits relative roots and assumes it is
  mounted at `/`. Served through `/node/`, it comes up blank.

`--abs-proxy-base-path` is *not* the flag that fixes that — in code-server
4.133.0 it only prefixes code-server's own `/absproxy/<port>` URLs. The
entrypoint passes it only when `CIRRUS_BASE_URL` is not `/`.

**Username.** `CIRRUS_NAMESPACE` should be templated as `ood-<%= user %>`. OOD
knows the authenticated username with certainty; the container does not. Without
it the bootstrap falls back to `$USER`, `$LOGNAME`, `id -un`, then the leaf of
`$HOME`, and warns on every line that the value was inferred. `id -un` is
deliberately *not* first: with no `/etc/passwd` entry it prints the uid as a
number and still exits 0, and `ood-54321` is not a namespace anyone has, so a
purely numeric candidate is rejected.

**Authentication.** JupyterLab's token and code-server's password are off:
`CIRRUS_JUPYTER_AUTH=none` and `--auth none`. That assumes the OOD proxy is the
only route to the port. The existing CIRRUS OOD apps instead generate a
per-session password in an init container and POST it from `view.html.erb`; if
you want that belt-and-braces behaviour here, set `CIRRUS_JUPYTER_AUTH=token`
for Jupyter and drop `--auth none` from the `code` branch of the entrypoint.

## kubeconfig bootstrap

`cirrus-kubeconfig-init` runs from the entrypoint before either server starts,
and is safe to re-run by hand mid-session.

The user's `$HOME/.kube/config` is **read and never written** — it is shared with
their Casper and Derecho sessions. Everything happens on a copy at `$KUBECONFIG`,
which is ephemeral by design: it is derived state, rebuilt every launch, so it
always reflects the current source config.

There is no kubeconfig in the image. The one that used to be baked in pinned the
cluster CAs, and went stale — failing TLS in every session — the first time one
rotated. The current file lives in object storage instead, at
`https://s3.k8s.ucar.edu:5443/cirrus-config/kubeconfig`; updating it there is all
a rotation needs. That address is only reachable on the UCAR network, so it is
fetched at launch, where a session pod can reach it, rather than at build time,
where CI cannot.

What it does:

0. Fetches the published kubeconfig into `~/.kube/cirrus-config` (bounded at
   about 20 s per attempt), after checking that what came back is a kubeconfig
   with contexts. That is the one file in the shared home it writes, and Casper
   and Derecho never read it. An existing copy that differs is moved to
   `cirrus-config.bak.<timestamp>`, not overwritten. If `~/.kube` is not
   writable the fetch lands in `$CIRRUS_PUBLISHED_KUBECONFIG` instead. A failed
   fetch is a warning; whatever is already on disk is still searched.
1. Refuses a `KUBECONFIG` containing `:`. kubectl treats that as a merge list and
   writes only to the first entry, so mutations would land somewhere the session
   does not read from.
2. Errors out, naming the CIRRUS docs and the fetch result, if no source config
   exists. It does not synthesise one.
3. Refuses to proceed if `KUBECONFIG` and `CIRRUS_KUBECONFIG_SRC` are the same
   file — compared by resolved path *and* `device:inode`, so a symlink or a
   differently-expanded `~` cannot slip past.
4. Copies the source to `$KUBECONFIG` at mode 0600.
5. Sets the current context to `mlc1`, or exits non-zero listing the contexts it
   did find. It never falls back to another cluster.
6. Sets the namespace from `CIRRUS_NAMESPACE`, validated as a DNS-1123 label — a
   silently normalised value would point the session at a namespace the user
   cannot access.
7. Rewrites the kubelogin `exec` args (with `yq`, not `sed`) to `--login
   devicecode`. There is no browser in this container, so nothing that wants a
   localhost redirect can work; device code prints a URL and a code to the
   terminal instead. It is also Azure kubelogin's default, which is what the
   CIRRUS kubeconfig has been using all along — so the public-client flow the
   Entra app registration needs is already known to work.
8. Points `--cache-dir` at the user's real `$HOME/.kube/cache/kubelogin` and
   points `exec.command` at `cirrus-kubelogin` — see below, because the token
   reuse story is not the one the design assumed.
9. Prints cluster, context, namespace and identity source.

If it fails, the session still starts. A pod that refuses to come up is a
crashloop the user cannot read; a session that starts with a broken kubeconfig
shows them the error and lets them fix it and re-run.

**Terminals stay on CIRRUS.** A user's own `~/.bashrc` runs after everything
the image puts in `/etc/profile.d`, so an `export KUBECONFIG=...` there used to
send the workshop to whatever cluster it named, and past the session token cache,
so every `kubectl` asked for a new sign-in. A prompt hook
(`/etc/cirrus/kubeconfig-guard.sh`, plus a `.csh` twin for tcsh) now resets
`KUBECONFIG` to `CIRRUS_SESSION_KUBECONFIG` before every prompt in bash, zsh and
tcsh, silently. It also catches `unset KUBECONFIG`, which would
otherwise fall back to the Casper `~/.kube/config`. `CIRRUS_KUBECONFIG_OVERRIDE=1`
turns it off for that shell. `cirrus-check` fails first on a `KUBECONFIG` that
is not the session copy, and `cirrus-kubeconfig-init` refuses to write its
output anywhere under `~/.kube`.

**So do notebook kernels.** A kernel has no prompt for the hook to run before,
and VS Code does not necessarily launch it with the server's environment, so a
`%%bash kubectl` cell could miss the session copy and ask for a new sign-in
after the terminal had already signed in.
`/opt/venv/etc/ipython/ipython_kernel_config.py` sets `KUBECONFIG` to the
session copy when each kernel starts, in both editors, and honours
`CIRRUS_KUBECONFIG_OVERRIDE` the same way.

> **First call authenticates.** With a cold token cache, the first `kubectl` in a
> terminal prints a device-code URL. Run one there before using the `kubernetes`
> Python client from a notebook — the exec plugin's prompt has nowhere to go
> inside a kernel, so it will just time out.

### Token caching, and why `exec.command` is a wrapper

The original plan was to point `--cache-dir` at the user's existing
`~/.kube/cache/` and let an unexpired token from their HPC session carry over.
That does not work, and it is worth writing down why.

kubelogin ≥ 0.2 keeps tokens in the Azure SDK's persistent cache
(`pkg/internal/token/persistentcache.go` → `azidentity/cache.New`), which on
Linux is **libsecret over DBus**. A pod has no Secret Service, so that cache
silently does not exist. `--cache-dir` holds only `auth.json`, the *account
record* — not a token. On a workstation the tokens live in
`~/.IdentityService/msal.cache`, encrypted (a JWE, `alg:dir`) with a key from
the keyring, so copying that file into a container achieves nothing either;
verified by doing it, and kubelogin still started a fresh device-code flow.

The visible symptom is severe: the credential plugin runs once per `kubectl`
invocation, so **every command starts a new device-code sign-in**. Two
`kubectl get pods` in a row means signing in twice.

So `cirrus-kubeconfig-init` rewrites `exec.command` in the *copy* to
`/usr/local/bin/cirrus-kubelogin`, which caches the ExecCredential kubelogin
prints — it already carries `status.expirationTimestamp` — keyed by the exec
args, and replays it until just before expiry. `flock` around the sign-in keeps
a notebook and a terminal reaching for a token at the same moment from
producing two prompts. The result is one sign-in per token lifetime (about an
hour) instead of one per command.

The cached file is a bearer token at mode 0600 under `$CIRRUS_STATE_DIR`, on the
pod's own tmpfs, never the shared home, gone when the session ends — the same
thing a keyring would be holding if there were one. `CIRRUS_TOKEN_CACHE=off`
disables all of it and puts plain `kubelogin` back in the config.

When the access token does expire, the user signs in again: without a keyring
there is no refresh token to work from. If a whole workshop of hourly re-auths
is too much, the options are a Secret Service in the pod (dbus + gnome-keyring,
unlocked at startup), Azure CLI as the login method (`--login azurecli`, whose
cache *is* a plaintext file), or workload identity — each a bigger change than
this wrapper, and each needing something from the cluster side.

## Running it in the BYO-image Jupyter OOD app

`ondemand-jupyter-k8s-image` can launch this image today, with no change to that
app — but only because of one file in here. That app sets an explicit pod
`command:`

    /bin/sh /ood-launch/launch.sh lab --config=/ood/ondemand_config.py --ServerApp.port=8080 --ServerApp.ip=0.0.0.0

and a `command:` overrides the image's `ENTRYPOINT`, so `entrypoint.sh` never
runs. `launch.sh` probes `/usr/local/bin/start.sh` then `/srv/start` for a
wrapper and, finding neither, execs `jupyter` straight from `$PATH`. That does
start a server — with no session kubeconfig, no home isolation and no uid
lookup, and with `KUBECONFIG` inherited from the image `ENV` pointing at a file
that was never created.

So the image ships `/usr/local/bin/start.sh`: run the common bootstrap, then
`exec` whatever `launch.sh` handed it. Jupyter's own settings — `base_url`,
password, `root_dir` — stay entirely with that app's mounted config, which is
what makes it work behind `/node/`.

To try it:

1. Push the image, since the cluster cannot pull from a laptop:
   `docker tag cirrus-workshop:dev hub.k8s.ucar.edu/ncote/cirrus-workshop:test && docker push …`
   (or push a branch and let CI do it).
2. Launch the app with that image reference.
3. In a session terminal: `cirrus-check`. `CIRRUS_NAMESPACE` is not set by that
   app, so the namespace is inferred from `$USER`/`id -un` — that app mounts a
   synthesized `/etc/passwd`, so the lookup resolves and `ood-<user>` comes out
   right. Set it explicitly for the dedicated apps.

## The introduction material

The material is **not in this image**. It lives in its own repository,
<https://github.com/NicholasCote/cirrus-intro-content>, and `cirrus-content-pull`
installs it into `CIRRUS_WORKDIR` at startup — a main page (`README.md`) and
eleven notebooks. Correcting a lesson is a push to that repo, not a rebuild and
re-tag of this one.

The cost is that a session now depends on the cluster being able to reach GitHub.
If it cannot, the pull fails loudly, the session still starts, and anything
already pulled is untouched; `cirrus-content-pull` retries it from a terminal.

The order is the delivery order, and it is deliberate — orientation before
tooling, then the four things every deployment is built on, then the platform
services:

| | page | runnable cells? |
| --- | --- | --- |
| 1 | `01-orientation.ipynb` — what CIRRUS is, the two sites, CIRRUS vs Casper/Derecho, access, namespaces, the services included | 3 |
| 2 | `02-containers.ipynb` — containers, and Harbor including scans and SBOMs | 11 |
| 3 | `03-kubernetes.ipynb` — kubectl, namespaces, Pod/Deployment/Service/Ingress/ConfigMap/Secret/PVC | 33 |
| 4 | `04-helm.ipynb` — charts, `template`, testing locally, and handing over to Argo CD | 22 |
| 5 | `05-argocd.ipynb` — GitOps, onboarding on CIRRUS, ownership, notifications | 5 |
| 6 | `06-secrets.ipynb` — OpenBao, SecretStore, ExternalSecret | 1 |
| 7 | `07-storage.ipynb` — PVCs and storage classes, GLADE, S3 | 3 |
| 8 | `08-github-actions.ipynb` — scale sets, BuildKit, CI best practice | none |
| 9 | `09-observability.ipynb` — Grafana, Loki, Prometheus, alerting | 1 |
| 10 | `10-workloads.ipynb` — Jupyter, Fission, MPI operator, LLM services | none |
| — | `99-troubleshooting.ipynb` | 20 |

### Notebooks are the source

Every lesson is a committed `.ipynb`. There is no second edition and no
generator: you edit the notebook, and that is the file that ships.

It used to be the other way round — Markdown was the source and
`tools/md2ipynb.py` generated a notebook edition of pages 1 to 5 at build time —
so each lesson existed twice in the working directory and only one of the two was
saveable. Editing the one in front of you usually meant editing the copy that
gets replaced next launch. Now there is one file per lesson, and the file you
edit is the file that persists.

Pages 6 to 10 and troubleshooting are still reference material rather than
walkthroughs — a web UI, a ticket, or a manifest you commit rather than a command
you run — so they are mostly prose, with few or no runnable cells. They are
notebooks because everything is, not because there is much to execute.

Anyone who would rather read Markdown can produce it, which is the other half of
why nothing generates it here:

```bash
jupyter nbconvert --to markdown 03-kubernetes.ipynb
```

Notebooks need something added to code-server: its built-in `ipynb` extension
only *renders* a notebook, so `ms-toolsai.jupyter` (the kernel provider) and
`ms-python.python` (the interpreter provider) are installed from Open VSX
alongside the YAML and Kubernetes ones. They are pinned like everything else and
recorded in `versions.txt`. Since the lessons are now notebooks and nothing
else, these two are load-bearing rather than optional.

The kernelspec is installed to `/usr/local/share/jupyter`, not into the venv,
and that is not a detail. JupyterLab searches `sys.prefix` and would find it
either way; the Jupyter extension does not, and its interpreter-based fallback
does not find `/opt/venv` either -- `ms-python.vscode-python-envs` searches
`.venv` under the workspace and `python-envs.globalSearchPaths`, nothing more.
With the kernelspec inside the venv, a notebook in VS Code fell back to the
system `/bin/python3` and reported `Running cells with 'Python 3.12.3' requires
the ipykernel package`. `/usr/local/share/jupyter` is on both editors' search
paths; the entrypoint additionally points `globalSearchPaths` at `/opt` and
hides the system interpreters from the kernel picker.

Those two pull in six more as dependencies (`debugpy`, `vscode-python-envs`,
`jupyter-renderers`, `jupyter-keymap`, `cell-tags`, `slideshow`) and cost about
**112 MB** of the 124 MB extension directory — against 224 KB for the material
itself — and with the Markdown edition gone they can no longer be dropped. Worth watching
on the next CI run: the Trivy gate is CRITICAL-only, and this much new
`node_modules` is the most likely thing to trip it.

The start page is still Markdown and neither editor renders it by default, so it
needs a nudge; see *How the main page opens*.

### How the notebooks are shaped

They were converted from the Markdown once, in September 2026, and hand-edited
since. Three things the conversion settled are worth preserving when you write a
new page, because each one was a bug found by running a notebook rather than
reading it:

**Shell cells use `%%bash`, not `!command` per line.** The pages are full of
heredocs (`cat > pod.yaml <<'EOF' … EOF`), and a heredoc cannot survive being
split into `!` lines. The cost is that each cell is its own subshell, which is
what the setup cell exists to fix.

**The setup cell carries the state that `%%bash` cannot.** Each `%%bash`
cell is its own subshell, so `IMG=…` in one cell is gone in the next and `cd`
never persists. The setup cell sets the working directory and `$IMG` in the
*kernel* instead — via `os.chdir()` and `os.environ` — and every `%%bash`
subprocess inherits both. Verified: a heredoc written in one cell is readable
from the next, with `$IMG` expanded.

**The setup cell's `kubectl` call is bounded, and that is not a nicety.** With a
cold token cache `kubectl` starts a device-code sign-in, and that prompt has
nowhere to appear inside a kernel. Unbounded, the *first cell of every notebook*
hangs forever. It now times out in 20s and prints the instruction to sign in from
a terminal and re-run. This is the same constraint that makes the notebooks a
terminal-first experience no matter what, and it is called out in each notebook's
preamble.

**Some steps cannot be cells at all**, and are Markdown fenced blocks on purpose:
an interactive shell, an endless reconcile loop, a `watch` with no bound, a
reference list full of `<placeholders>`. A `-w` watch that *is* worth running is
wrapped in `timeout N` so it shows what it is meant to show and then ends instead
of hanging the kernel.

If you add a page, the check to run is "would every cell terminate on its own" —
and the way to answer it is to execute the notebook, not to read it:

```bash
jupyter nbconvert --to notebook --execute --allow-errors \
  --ExecutePreprocessor.timeout=120 --output-dir /tmp --output done.ipynb \
  ~/cirrus-intro/02-containers.ipynb
```

### Why it is pulled into the working directory

JupyterLab serves nothing outside `ServerApp.root_dir`, and code-server will only
open a folder's `README.md` on launch. Both therefore need the material to be in
the directory they open, which is `CIRRUS_WORKDIR` — so that is where the pull
puts it, rather than a subdirectory of it.

That directory is also where the lessons have you write manifests, which is why
the pull is `nbgitpuller` and not `git clone` or a copy. On the second launch it
commits whatever you changed, merges the new material with `-Xours`, and so
refreshes the pages nobody touched while keeping every edited notebook, every
manifest and every scratch file. Verified: a notebook that has been run keeps the
student's copy, an untouched one takes the correction, and `k8s/pod.yaml` is not
noticed either way.

Two consequences worth knowing:

* `CIRRUS_WORKDIR` must be empty or already a checkout. `GitPuller.pull()` is
  `if not os.path.exists(repo_dir): initialize_repo() else: update()`, and
  `update()` runs `git fetch`, which fails outside a checkout. The entrypoint has
  already created the directory by then, so `cirrus-content-pull` removes it with
  `rmdir` — which refuses anything non-empty — and refuses outright if there are
  files in it that are not a checkout.
* Nothing else may write into it before the pull. `JUPYTER_CONFIG_DIR` used to,
  which is why `CIRRUS_PERSIST_DIR` is `$HOME/.cirrus` and not the working
  directory: a `.jupyter` written before the first pull would have blocked every
  pull after it, permanently.

If the pull fails, the directory is recreated empty regardless — `root_dir`
pointing at a path that does not exist makes jupyter-server refuse to start, so
losing it would turn "no material this time" into a session that never comes up.

### How the main page opens

The main page is the one piece of Markdown left, and both editors need two
things for it: a default *viewer* for Markdown, and the file to open on launch.
The lessons need neither — a notebook opens in a notebook editor by itself.

| | rendered by default | opened on launch |
| --- | --- | --- |
| JupyterLab | `overrides.json` under `/opt/venv/share/jupyter/lab/settings` points `defaultViewers` for `markdown` at `Markdown Preview` | `--LabApp.default_url=/lab/tree/<path>`, the path relative to `root_dir` |
| code-server | `workbench.editorAssociations` maps the start page's path to `vscode.markdown.preview.editor`, in the settings the entrypoint seeds | `workbench.startupEditor: readme` |

### Why the main page is called README.md

Because that is the only filename code-server can be made to open, and this is
worth writing down since the obvious approach is wrong in a way that costs you
the whole session's folder.

`code-server [flags] <path>...` looks like it takes a list. It does not.
`out/node/routes/vscode.js` resolves **only the last positional entry**, and uses
it only if it is a directory (→ `folder`) or a `.code-workspace` (→ `workspace`).
A trailing *regular file* matches neither branch, so the redirect is skipped
entirely and the session opens with **no folder at all** — the file is not opened
and the working directory is lost with it. There is no `--open-file` flag; the
`payload=[["openFile",…]]` query parameter exists but only folder and workspace
survive code-server's redirect, so it cannot be reached from the CLI.

What does work is `workbench.startupEditor: "readme"`, which opens a readme from
the root of the opened folder, in preview. Hence: the main page is the working
directory's `README.md`, the topic pages live in `cirrus-intro/`, and code-server is
passed the folder and nothing else. The setting falls back to the welcome page
when there is no readme, so it is written as `none` when the seed failed.

JupyterLab has no such constraint — `--LabApp.default_url` opens any path under
`root_dir` — but pointing it at the same `README.md` keeps one main page instead
of two. It is dropped with a warning if the page is not under `CIRRUS_WORKDIR`,
and not set at all in the BYO-image OOD app, which supplies its own Jupyter
config. `cirrus-intro` covers that case, and the tcsh-terminal case, and someone
who closed the tab:

```bash
cirrus-intro          # list the pages, main page first as 0
cirrus-intro 2        # read page 2 -- the number is the file's own prefix
cirrus-intro helm     # or match on the filename
cirrus-intro --path   # where the topic pages are
cirrus-intro --main   # where the main page is
```

### Editing the material

Edit the notebooks in the content repository and push. Nothing is rebuilt and
nothing has to be registered: `cirrus-intro` takes each page's
title from its first heading and its selector from the numeric prefix on its
filename, so adding a page is adding a file. The only name that is wired is
`CIRRUS_START_PAGE`, and the `editorAssociations` glob derived from it and
`CIRRUS_WORKDIR` at runtime.

Editing a notebook means committing JSON, so keep the diffs readable: clear the
outputs before you commit (**Kernel → Restart Kernel and Clear Outputs**, or
`jupyter nbconvert --clear-output --inplace <page>.ipynb`). The committed pages
have no outputs and no execution counts, which is also what makes the
"has the user run this?" comparison in `seed_intro_pages()` work.

The pages assume as little about the cluster as they can. Demo workloads use the
image the session is already running —

```bash
kubectl get pod "$(hostname)" -o jsonpath='{.spec.containers[0].image}'
```

— rather than a Docker Hub reference, so nothing depends on the cluster having a
route to the public internet, and nothing in the material has to be edited when
the image is retagged. The Helm page works from a local chart for the same
reason. The deeper hands-on workshops it hands off to are linked from the main
page, along with `NCAR/cirrus-examples`, which is where the later pages send
people for chart templates rather than reproducing them.

The later pages do name site-specific things — the two Argo CD endpoints, the
Harbor, OpenBao, Grafana, JupyterHub, S3 and FaaS hostnames, the `ceph-kubepv`
and `cephfs` storage classes, the `traefik-internal`/`traefik-external` ingress
classes. Those are stable enough to be worth stating plainly rather than
gesturing at, and they are all sourced from the NCAR HPC documentation and
<https://cirrus.k8s.ucar.edu/>. They are the lines to re-check when that
documentation changes.

## Learn mode

`entrypoint.sh learn` runs the same bootstrap as the other modes, without
changes: nss_wrapper, home isolation, the content pull, `cirrus-kubeconfig-init`,
`$SHELL` resolution, and the idle watcher. It then execs a small FastAPI app
(`learn/app.py`, installed at `/opt/cirrus/learn`, run from its own venv at
`/opt/cirrus/learn-venv` so none of it ends up in the notebook kernel's
environment) on `0.0.0.0:$CIRRUS_PORT`.

The page shows the lesson on the left and a terminal on the right. The terminal
is xterm.js, vendored into `static/vendor/` at build time, talking to a pty in
the container over a websocket.

**Proxy.** It is served through `/rnode/`, which strips the prefix. Every URL the
page uses (`static/…`, `api/…`, `ws/term`) is relative with no leading slash, and
the page switches lessons with the fragment (`#lesson=02-check.md&at=anchor`), so
it never moves below the prefix root. It works under any prefix as a result.
`CIRRUS_BASE_URL` plays no part, and there is no init container for this mode.

**Terminal.** There is one per session: `$SHELL -l` in `$CIRRUS_WORKDIR`,
inheriting the bootstrap's environment, so `/etc/profile.d/cirrus.sh` and the
kubeconfig guard apply as they do in the editors' terminals. It is not tied to
the websocket:

- A page reload reattaches to the same shell and replays the last 256 KB of
  output.
- Several tabs share the shell, and the most recent resize wins.
- After `exit`, the next key starts a new shell.

The device-code sign-in prompt from kubectl appears in this terminal like any
other output. URLs in the output are links (xterm's web-links addon), so the
sign-in page is one click away.

The clipboard keys follow the browser's conventions rather than a terminal's,
since copying the device code out is the first thing anyone does:

| key | does |
| --- | --- |
| `Ctrl+C` | copy the selection. Never sent to the shell |
| `Ctrl+V` | paste, as a bracketed paste |
| `Ctrl+Shift+C` | interrupt: sends `^C` to the running command |

Cmd+C and Cmd+V on a Mac are the browser's own and are untouched. A lesson
telling the reader to "press Ctrl-C" to stop something means `Ctrl+Shift+C`
here.

**Lessons.** The lessons are read from `$CIRRUS_LEARN_DIR`, which defaults to
`$CIRRUS_WORKDIR`: the material nbgitpuller pulls, the same files the editors
open. The start page (`$CIRRUS_START_PAGE`, `README.md`) comes first, then files
named `<number>-*.ipynb` or `<number>-*.md` in numeric order. If a lesson exists
as both, the `.md` is listed. Each title is the first `# ` heading, the same rule
`cirrus-intro` uses, except that a `# comment` inside a code block is not taken
for a heading. Lessons are rendered with markdown-it (CommonMark plus tables)
and sanitized with nh3.

Notebooks are rendered as they are, with no conversion step and no Markdown
edition to keep in step. A lesson edited in JupyterLab or VS Code shows up on the
next page load. Markdown cells render as written, outputs are not shown (the
workshop notebooks are committed without any), and code cells become blocks:

| notebook cell | in the app |
| --- | --- |
| `%%bash` (or `%%sh`) | a bash block with the magic removed: **Run** and **Copy** |
| `%%bash` whose first line is `# norun` | **Copy** only |
| only `!command` lines | a bash block with the `!` removed |
| the workshop's Python setup cell | its shell equivalent, **Run** and **Copy**: `cd` into the lesson's directory and set `IMG` |
| any other Python cell | **Copy**, marked "run in JupyterLab" |

The setup cell needs that translation. In the kernel, every `%%bash` cell
inherits the directory and `IMG` that the setup cell sets, but a terminal would
not. It is recognised by its `os.chdir(here|workdir)` and `CIRRUS_WORKDIR`, and a
`here = workdir / 'k8s'` line picks the subdirectory. Python cells that do
anything else are shown, not translated.

The renderer rewrites some links:

- Links between lessons are rewritten to fragments the page routes on, so
  navigation stays in the app. A link to `01-x.ipynb` reaches `01-x.md` if that
  is what is listed, and the other way round.
- `#anchor` links and GitHub-style heading ids keep working.
- Other relative links and images are served from the lesson directory by
  `api/file`, which refuses paths outside that directory.

Two conventions add interactive parts on top of plain Markdown. Both still read
normally on GitHub:

| in the lesson | in the app |
| --- | --- |
| ` ```bash ` fenced block | **Run** (types the block into the terminal as a bracketed paste and presses Enter) and **Copy** |
| ` ```bash norun ` | **Copy** only, for watches, interactive commands and `<placeholders>` |
| ` ```bash ` containing a `<placeholder>` (outside a heredoc) | **Copy** only, `norun` or not. Run as written it is a syntax error |
| any other fenced block | **Copy** |
| a line `:::check N` on its own | **Check**, which runs `cirrus-check N` and shows its output and pass/fail inline in the lesson, not in the terminal |

The check's output is streamed back as it runs. The first kubectl call of a
session may be a device-code sign-in, and streaming means that prompt shows up
in the lesson pane while it waits, instead of after the 300 s timeout.

**Demo.** `learn-demo/` (installed at `/opt/cirrus/learn-demo`) holds a start
page and two lessons that exercise all of the above, and `labs/lab90.sh` is the
matching `cirrus-check 90` hook. It checks for a file that lesson 2 has you
create, so it passes or fails on the lesson's own step and not on the state of
the cluster. 90 keeps it clear of the real lab numbers. Set
`CIRRUS_LEARN_DIR=/opt/cirrus/learn-demo` to use them in place of the material.

```bash
# locally, at http://localhost:8888/, with the real material
docker run --rm -p 8888:8080 --user 54321:54321 -e HOME=/tmp/cirrus/home \
  -e CIRRUS_CONTENT_REPO=https://github.com/NicholasCote/cirrus-intro-content \
  -e CIRRUS_SKIP_CLUSTER_CHECKS=1 cirrus-workshop:dev learn

# the demo lessons instead
docker run --rm -p 8888:8080 --user 54321:54321 -e HOME=/tmp/cirrus/home \
  -e CIRRUS_LEARN_DIR=/opt/cirrus/learn-demo -e CIRRUS_SKIP_CLUSTER_CHECKS=1 \
  cirrus-workshop:dev learn
```

The lessons' code is bash (`%%bash` cells), and the terminal is the user's
`$SHELL`. zsh copes with almost all of it. tcsh does not, so learn mode is best
used with bash or zsh.

## Home directory isolation

`$HOME` is the user's GLADE home, shared with Casper and Derecho. A wheel
installed from this image into `~/.local` can break their HPC sessions outright:
different glibc, different CPU features. So the entrypoint redirects everything
cache-like into `$CIRRUS_STATE_DIR` (`/tmp/cirrus`) — `PIP_USER`,
`PYTHONUSERBASE`, `XDG_*`, `JUPYTER_DATA_DIR`, `JUPYTER_RUNTIME_DIR`,
`IPYTHONDIR`, `HELM_*` — and writes nothing to `$HOME/.local`, `$HOME/.jupyter`
or `$HOME/.config`.

`JUPYTER_CONFIG_DIR` is the one that needs care rather than redirection to
`/tmp`: it holds the user's Lab settings and workspace layout, which are worth
keeping between sessions. Its default is `$HOME/.jupyter`, and `jupyter_core`
writes a `migrated` marker into it on the very first command — so it is pointed
at `$CIRRUS_PERSIST_DIR/jupyter` instead, which persists without putting anything
new in the shared home's dotfiles.

Only four things in `$HOME` are touched: `$HOME/cirrus-intro` (the working
directory, so the material and the user's own files survive the session),
`$HOME/.cirrus` (Lab settings — outside the working directory, which has to stay
a pure checkout), the kubelogin token cache, and `$HOME/.kube/cache` — kubectl's discovery cache,
which it writes next to the kubeconfig no matter what and which their HPC
sessions already share. Neither is a dotfile that can break a Casper or Derecho
login.

`/etc/profile.d/cirrus.sh` assigns every variable as `${VAR:-default}`. Terminals
opened inside a session re-source it, and an unconditional `KUBECONFIG=` there
would silently discard what OOD set at launch.

## Local testing

```bash
# build
docker build -t cirrus-workshop:dev cirrus-workshop-image/

# JupyterLab, as a uid that exists nowhere in the image, with a read-only
# kubeconfig mounted the way OOD mounts the user's home
docker run --rm -p 8888:8080 \
  --user 54321:54321 \
  -e HOME=/tmp/cirrus/home \
  -e CIRRUS_NAMESPACE=ood-$(id -un) \
  -e CIRRUS_KUBECONFIG_SRC=/mnt/kubeconfig \
  -v "$HOME/.kube/config:/mnt/kubeconfig:ro" \
  cirrus-workshop:dev jupyter
# -> http://localhost:8888/

# code-server
docker run --rm -p 8888:8080 --user 54321:54321 \
  -e HOME=/tmp/cirrus/home cirrus-workshop:dev code

# reproduce a session's environment without starting a server
docker run --rm -it --user 54321:54321 -e HOME=/tmp/cirrus/home \
  cirrus-workshop:dev bootstrap bash -l
```

Behind a real OOD `/node/` prefix, pass it in:

```bash
docker run --rm -p 8888:8080 -e CIRRUS_BASE_URL=/node/host/8080/ \
  cirrus-workshop:dev jupyter   # -> http://localhost:8888/node/host/8080/
```

## Helpers

`cirrus-intro` reads the introduction pages from a terminal, and
`cirrus-versions` prints the pinned tool versions. Both are covered above.

### Verification helper

`cirrus-check [lab-number]` checks the session itself: kubeconfig present,
readable, and not the user's own file; context is `mlc1`; namespace matches
`ood-<user>`; the isolation variables really do point outside `$HOME`; a token
can be obtained (`kubectl auth whoami`); and an authorized call comes back
(`kubectl auth can-i list pods -n <ns>`). Pass/fail per check, non-zero exit if
any failed. `CIRRUS_SKIP_CLUSTER_CHECKS=1` runs the local half only.

Per-lab assertions drop in as `/opt/cirrus/labs/lab<N>.sh`, each defining a
`lab_checks()` function built from the same helpers:

```bash
# /opt/cirrus/labs/lab3.sh
lab_checks() {
    check    "lab 3 deployment exists"  kubectl get deploy/hello -n "$NAMESPACE"
    check_eq "lab 3 replica count" "3"  "$(kubectl get deploy/hello -n "$NAMESPACE" -o jsonpath='{.status.readyReplicas}')"
    check_out "lab 3 service is a ClusterIP" "ClusterIP" kubectl get svc/hello -n "$NAMESPACE"
}
```

`cirrus-check 3` runs the environment checks and then that file. A lab number
with no module installed is a failure, not a silent pass.

The modules live in `labs/` in this directory and are installed to
`/opt/cirrus/labs/`. Only the learn-mode demo's `lab90.sh` is there so far.

## Vulnerability scanning

`.github/workflows/build.yml` runs Trivy on the built image before the push, and
`build-push` will not run unless it passes. The gate is **CRITICAL only**, with
HIGH reported but not blocking: most HIGHs in an image like this are Go
standard-library findings inside third-party CLIs, fixable only by an upstream
rebuild, and gating on them produces a red pipeline nobody can turn green.

Two HIGHs are known and expected in the report: `msgpack` vendored inside pip
(whose HTTP cache this image disables via `PIP_NO_CACHE_DIR=1`) and `js-yaml`
inside code-server's own node tree (fixed in 4.3.1; code-server 4.133.0 is the
latest release and still bundles 4.3.0).

Two hardening steps came out of that scan: `apt-get upgrade` runs before the
package install so base-image patches are picked up, and
`/usr/share/python-wheels` is deleted after the venv is built -- the deb ships pip
24.0 and setuptools 68.1.2 wheels there purely to bootstrap `venv`, years behind
what the venv ends up with, and scanners correctly flag them.

## CI

`.github/workflows/build.yml` -- at the **repository root**, not in this
directory: GitHub only reads workflows from `<repo-root>/.github/workflows/`, and
one nested in a subdirectory is silently ignored, which looks exactly like a repo
with no CI. The image lives in `cirrus-workshop-image/` and the workflow points at
it via `CONTEXT`.

Following `cirrus-jhub-images`: the `CIRRUS-4x8` runner group, buildx against
`tcp://buildkitd.arc-systems:1234`, Harbor login from
`HARBOR_LOGIN`/`HARBOR_SECRET`, registry layer cache with
`image-manifest=true,mode=max`. `DOCKER_BUILD_SUMMARY` and
`DOCKER_BUILD_RECORD_UPLOAD` are off, as the daemonless buildkitd runners here
require.

Two jobs. `scan` builds the image to a local tarball -- these runners have no
docker daemon, so there is nothing to `docker run` against, but buildx can write
an OCI tar and Trivy reads it directly -- and fails on CRITICAL. `build-push`
runs only if that passed, and pushes the short SHA plus either the semver tag (on
a `x.y.z` tag push) or `:latest` (on `main`).

## Bumping versions

1. Change the `ARG` in the `Dockerfile`. Nothing else hardcodes a version.
2. Build, then run `cirrus-versions --check` in the image — it re-runs every tool
   and fails if any reports something other than the recorded pin.
3. Tag `x.y.z` to publish.

kubectl is the one with a rule attached: it must match the CIRRUS control plane
minor and must not lead it. The clusters are upgraded roughly quarterly, so bump
it after an upgrade lands, never in anticipation of one.

`PET_COMMIT` follows `ms-python.vscode-python-envs`, which is not pinned: the
Python extension pulls in whatever Open VSX has newest. Open VSX only carries the
universal build, which leaves out the `pet` interpreter locator, so the image
builds it from source. When the python-envs directory under
`/opt/cirrus/code-server-extensions` changes version, re-pin `PET_COMMIT` to the
last commit on `microsoft/python-environment-tools` before that release.
