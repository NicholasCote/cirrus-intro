#!/usr/bin/env bash
#
# CIRRUS workshop entrypoint.  Usage: entrypoint.sh {jupyter|code|learn}
#
# Every mode shares this image and this entrypoint. The common bootstrap runs
# first -- runtime uid, home isolation, kubeconfig -- and then the requested
# server is exec'd so it becomes PID 1 and gets the pod's signals directly.

set -euo pipefail

PROG="cirrus-entrypoint"
# Diagnostics go to stderr, always. In the OOD path both streams land in the
# pod log either way, and `entrypoint.sh bootstrap <cmd>` has to leave stdout
# clean for <cmd> -- otherwise a bootstrap log line ends up inside whatever the
# caller was capturing.
log()  { printf '%s: %s\n' "$PROG" "$*" >&2; }
warn() { printf '%s: WARNING: %s\n' "$PROG" "$*" >&2; }

usage() {
    cat >&2 <<USAGE
usage: entrypoint.sh {jupyter|code|learn}
       entrypoint.sh bootstrap [command...]

  jupyter     JupyterLab   (OOD app: CIRRUS Workshop (Jupyter))
  code        code-server  (OOD app: CIRRUS Workshop (VS Code))
  learn       a Markdown lesson beside a terminal (/opt/cirrus/learn)

  bootstrap   Run the common bootstrap only -- runtime uid, home isolation,
              kubeconfig -- then exec command... if one was given, or print a
              summary and exit. This is what the tests drive, and it is the way
              to reproduce a session's environment by hand without starting a
              server.
USAGE
}

MODE="${1:-}"
case "$MODE" in
    jupyter|code|learn|bootstrap) shift ;;
    ""|-h|--help) usage; exit 2 ;;
    *) printf '%s: ERROR: unknown mode: %s\n' "$PROG" "$MODE" >&2; usage; exit 2 ;;
esac

# ===========================================================================
# Common bootstrap
# ===========================================================================

STATE_DIR="${CIRRUS_STATE_DIR:-/tmp/cirrus}"
export CIRRUS_STATE_DIR="$STATE_DIR"

# $HOME is the user's GLADE home in the OOD path. Standalone (docker run
# --user 54321:54321) there may be no $HOME at all, so give it somewhere
# writable rather than letting every ~-relative path expand to "/".
if [ -n "${HOME:-}" ] && [ ! -d "$HOME" ]; then
    mkdir -p -- "$HOME" 2>/dev/null || true
fi
if [ -z "${HOME:-}" ] || [ ! -d "${HOME:-}" ]; then
    warn "\$HOME is unset or unusable (${HOME:-<unset>}); using ${STATE_DIR}/home"
    HOME="${STATE_DIR}/home"
    export HOME
fi

mkdir -p \
    "${STATE_DIR}" \
    "${STATE_DIR}/kube" \
    "${STATE_DIR}/cache" \
    "${STATE_DIR}/data" \
    "${STATE_DIR}/config" \
    "${STATE_DIR}/state" \
    "${STATE_DIR}/pythonuserbase" \
    "${STATE_DIR}/jupyter/data" \
    "${STATE_DIR}/jupyter/runtime" \
    "${STATE_DIR}/ipython" \
    "${STATE_DIR}/helm/cache" \
    "${STATE_DIR}/helm/config" \
    "${STATE_DIR}/helm/data" \
    "${STATE_DIR}/code-server" \
    "${HOME}" 2>/dev/null || true

# ---------------------------------------------------------------------------
# Runtime uid.
#
# OOD sets runAsUser/runAsGroup to the user's real NFS uid/gid, which has no
# /etc/passwd entry here. Most things do not care; git ("fatal: unable to look
# up current user"), ssh, and some shell prompts do. nss_wrapper answers the
# lookup from a writable copy of /etc/passwd instead of us pretending we can
# write to /etc.
# ---------------------------------------------------------------------------
setup_nss_wrapper() {
    local uid gid lib want_name want_group cur_name cur_group
    local passwd_file group_file need_passwd=0 need_group=0
    uid="$(id -u)"
    gid="$(id -g)"

    # The names OOD tells us. They are the authority: the container cannot know
    # them, and the pod spec passes both.
    want_name="${USER:-${NB_USER:-}}"
    case "${want_name}" in ''|*[!a-zA-Z0-9._-]*) want_name="" ;; esac
    [ -n "$want_name" ] || want_name="cirrus-${uid}"
    want_group="${GROUP:-}"
    case "${want_group}" in *[!a-zA-Z0-9._-]*) want_group="" ;; esac

    # `|| true` on both: with no entry, getent exits 2, pipefail propagates it and
    # set -e kills the entrypoint here -- before it has logged anything, so the
    # session dies with an empty log. That is the k8s case, where nothing has
    # synthesised an entry.
    cur_name="$(getent passwd "$uid" 2>/dev/null | cut -d: -f1 || true)"
    cur_group="$(getent group "$gid" 2>/dev/null | cut -d: -f1 || true)"

    # "Does an entry exist" is the wrong question, and asking it is what made
    # every prompt read 41188@pod instead of ncote@pod. Container runtimes
    # synthesise an entry whose *name is the uid* --
    #   41188:*:41188:1000:container user:/:/bin/sh
    # -- which satisfies a existence check while being useless: getpwuid returns
    # "41188", so bash's \u, whoami, git and ssh all show a number.
    if [ -z "$cur_name" ] || [ "$cur_name" = "$uid" ]; then
        need_passwd=1
    else
        case "$cur_name" in
            *[!0-9]*) : ;;          # has a non-digit: a real name, leave it alone
            *) need_passwd=1 ;;     # all digits: the uid wearing a name's clothes
        esac
    fi

    # Likewise the group. gid 1000 resolves to the image's own "ubuntu" group, so
    # without this the session reports gid=1000(ubuntu) for a user whose group is
    # ncar. Only when OOD told us the real name.
    if [ -n "$want_group" ] && [ "$cur_group" != "$want_group" ]; then
        need_group=1
    fi

    if [ "$need_passwd" -eq 0 ] && [ "$need_group" -eq 0 ]; then
        return 0
    fi

    lib="$(cat /opt/cirrus/nss_wrapper_lib 2>/dev/null || true)"
    if [ -z "$lib" ] || [ ! -r "$lib" ]; then
        warn "libnss_wrapper.so was not found; the session will report uid ${uid} as"
        warn "'${cur_name:-<unresolved>}' and tools that call getpwuid() may complain."
        return 0
    fi

    passwd_file="${STATE_DIR}/passwd"
    group_file="${STATE_DIR}/group"

    # Existing entries for this uid/gid are filtered out rather than shadowed:
    # nss_wrapper takes the first match, so leaving the runtime's numeric line in
    # place would win over ours.
    grep -v "^[^:]*:[^:]*:${uid}:" /etc/passwd > "$passwd_file" 2>/dev/null || true
    printf '%s:x:%s:%s:CIRRUS workshop user:%s:/bin/bash\n' \
        "$want_name" "$uid" "$gid" "$HOME" >> "$passwd_file"

    if [ -n "$want_group" ]; then
        grep -v "^[^:]*:[^:]*:${gid}:" /etc/group > "$group_file" 2>/dev/null || true
        printf '%s:x:%s:\n' "$want_group" "$gid" >> "$group_file"
    else
        cp /etc/group "$group_file"
        getent group "$gid" >/dev/null 2>&1 || printf '%s:x:%s:\n' "$want_name" "$gid" >> "$group_file"
    fi

    export NSS_WRAPPER_PASSWD="$passwd_file"
    export NSS_WRAPPER_GROUP="$group_file"
    export LD_PRELOAD="${lib}${LD_PRELOAD:+:${LD_PRELOAD}}"
    export USER="$want_name"
    export LOGNAME="${LOGNAME:-$want_name}"
    log "uid ${uid} resolves as '${want_name}'${want_group:+, gid ${gid} as '${want_group}'} (via nss_wrapper)"
}
setup_nss_wrapper

# ---------------------------------------------------------------------------
# Home directory isolation.
#
# $HOME is shared with Casper and Derecho. Caches, per-session state and
# anything pip might install go to $STATE_DIR; we do not write to $HOME/.local,
# $HOME/.jupyter or $HOME/.config at all. PIP_USER is forced off rather than
# defaulted, because that is the one that quietly poisons the user's HPC
# sessions with wheels built for this image's glibc and CPU features.
# ---------------------------------------------------------------------------
export PIP_USER=false
export PYTHONUSERBASE="${PYTHONUSERBASE:-${STATE_DIR}/pythonuserbase}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-${STATE_DIR}/cache}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-${STATE_DIR}/data}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-${STATE_DIR}/config}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-${STATE_DIR}/state}"
export JUPYTER_DATA_DIR="${JUPYTER_DATA_DIR:-${STATE_DIR}/jupyter/data}"
export JUPYTER_RUNTIME_DIR="${JUPYTER_RUNTIME_DIR:-${STATE_DIR}/jupyter/runtime}"
export IPYTHONDIR="${IPYTHONDIR:-${STATE_DIR}/ipython}"
export HELM_CACHE_HOME="${HELM_CACHE_HOME:-${STATE_DIR}/helm/cache}"
export HELM_CONFIG_HOME="${HELM_CONFIG_HOME:-${STATE_DIR}/helm/config}"
export HELM_DATA_HOME="${HELM_DATA_HOME:-${STATE_DIR}/helm/data}"

# ---------------------------------------------------------------------------
# Working directory. The one place in $HOME this image writes, by design:
# notebooks and manifests the user makes during the workshop should still be
# there next session.
# ---------------------------------------------------------------------------
export CIRRUS_WORKDIR="${CIRRUS_WORKDIR:-${HOME}/cirrus-intro}"

# Never $HOME itself. OOD remembers the last values submitted on the launch form,
# so a working directory of $HOME saved from an earlier session arrives here as
# CIRRUS_WORKDIR=$HOME whatever the form's own default says -- and this is the
# directory the material is pulled into and the editor opens. Pointed at a GLADE
# home it put the start page loose among everything already there, and once the
# material came from git it stopped working altogether, because a home directory
# full of files is not a checkout nbgitpuller can take over.
#
# submit.yml.erb shapes this too, and that is the fix that reaches a session
# first. This is here because the image cannot assume it was launched by that
# erb, or by that version of it.
if [ "${CIRRUS_WORKDIR%/}" = "${HOME%/}" ]; then
    warn "CIRRUS_WORKDIR was \$HOME (${HOME}), which cannot hold the material."
    warn "Using ${HOME%/}/cirrus-intro instead."
    CIRRUS_WORKDIR="${HOME%/}/cirrus-intro"
    export CIRRUS_WORKDIR
fi

if ! mkdir -p -- "$CIRRUS_WORKDIR" 2>/dev/null; then
    warn "could not create ${CIRRUS_WORKDIR}; falling back to ${STATE_DIR}/cirrus-intro"
    warn "(files saved there do NOT persist past this session)"
    CIRRUS_WORKDIR="${STATE_DIR}/cirrus-intro"
    mkdir -p -- "$CIRRUS_WORKDIR"
fi

# Where workshop state persists, and deliberately NOT inside CIRRUS_WORKDIR.
#
# It used to be $HOME/cirrus-workshop, created whatever the working directory
# was, so a session left behind a directory that looked empty because all it held
# was a hidden .jupyter. Putting it in the working directory instead would fix
# the clutter and break the pull: CIRRUS_WORKDIR has to be empty or a checkout
# for nbgitpuller to clone into it, and a .jupyter written before the first pull
# is neither -- permanently, since the next launch would find it again.
#
# A dotted directory of our own keeps the workshop directory a pure checkout,
# stays out of both file browsers, and is never $HOME itself.
export CIRRUS_PERSIST_DIR="${CIRRUS_PERSIST_DIR:-${HOME}/.cirrus}"
if ! mkdir -p -- "$CIRRUS_PERSIST_DIR" 2>/dev/null; then
    warn "could not create ${CIRRUS_PERSIST_DIR}; settings will not persist past this session"
    CIRRUS_PERSIST_DIR="${STATE_DIR}/persist"
    export CIRRUS_PERSIST_DIR
    mkdir -p -- "$CIRRUS_PERSIST_DIR"
fi

# JUPYTER_CONFIG_DIR is the one Jupyter path worth keeping between sessions: it
# holds the user's Lab settings and workspace layout. jupyter_core writes a
# "migrated" marker into it on the very first command, so it has to be set before
# anything Jupyter-related runs.
export JUPYTER_CONFIG_DIR="${JUPYTER_CONFIG_DIR:-${CIRRUS_PERSIST_DIR}/jupyter}"

# Backstop, whoever set it and however: $HOME/.jupyter is read by the user's
# Casper and Derecho sessions, and a config written by this image can break them.
# CIRRUS_ALLOW_HOME_JUPYTER=1 for anyone who genuinely wants that.
if [ "$JUPYTER_CONFIG_DIR" = "${HOME}/.jupyter" ] && [ "${CIRRUS_ALLOW_HOME_JUPYTER:-0}" != "1" ]; then
    warn "JUPYTER_CONFIG_DIR was \$HOME/.jupyter, which your Casper and Derecho sessions read."
    warn "Using ${STATE_DIR}/jupyter/config for this session instead (settings will not persist)."
    warn "Set CIRRUS_ALLOW_HOME_JUPYTER=1 if you really want the shared one."
    export JUPYTER_CONFIG_DIR="${STATE_DIR}/jupyter/config"
fi
mkdir -p -- "$JUPYTER_CONFIG_DIR" 2>/dev/null || \
    warn "could not create ${JUPYTER_CONFIG_DIR}; JupyterLab settings will not persist"

# ---------------------------------------------------------------------------
# The workshop material.
#
# Pulled from git at startup rather than shipped in the image, so a correction
# to a lesson reaches the next session without rebuilding and re-tagging.
# CIRRUS_CONTENT_REPO is where from; see bin/cirrus-content-pull for why the
# pull is nbgitpuller and not a clone.
#
# It lands directly in CIRRUS_WORKDIR -- the directory both editors open -- so
# the start page, the lessons, and the manifests written during a lesson are one
# directory rather than three. Jupyter serves nothing outside its root_dir, and
# code-server will only open a folder's README.md on launch, so both editors
# need the material to be exactly there and nowhere else.
# ---------------------------------------------------------------------------
CIRRUS_START_PAGE="${CIRRUS_START_PAGE:-README.md}"
export CIRRUS_START_PAGE

# Absolute path of the start page once installed, or empty for "do not open one".
START_PAGE_PATH=""

if [ "${CIRRUS_PULL_CONTENT:-1}" = "0" ]; then
    log "CIRRUS_PULL_CONTENT=0: leaving ${CIRRUS_WORKDIR} as it is"
else
    cirrus-content-pull || true
fi

# Whatever happened above, this directory has to exist: it is JupyterLab's
# root_dir and the folder code-server opens, and neither starts without it.
mkdir -p -- "$CIRRUS_WORKDIR" 2>/dev/null || \
    warn "could not create ${CIRRUS_WORKDIR}; the editor may refuse to start"

if [ -f "${CIRRUS_WORKDIR}/${CIRRUS_START_PAGE}" ]; then
    START_PAGE_PATH="${CIRRUS_WORKDIR}/${CIRRUS_START_PAGE}"
else
    warn "no ${CIRRUS_START_PAGE} in ${CIRRUS_WORKDIR}; the editor will open with"
    warn "nothing selected. Retry the pull with 'cirrus-content-pull'."
fi

# ---------------------------------------------------------------------------
# kubeconfig. A failure here is loud but not fatal: a session that refuses to
# start is a crashloop the user cannot read, while a session that starts with a
# broken kubeconfig shows them the error in a terminal and lets them re-run
# cirrus-kubeconfig-init once it is fixed.
# ---------------------------------------------------------------------------
export KUBECONFIG="${KUBECONFIG:-${STATE_DIR}/kube/config}"
# Deliberately NOT defaulted here. Setting it would make the bootstrap think an
# operator chose this path, and would beat the preference order in
# cirrus-kubeconfig-src -- which is exactly the bug that had OOD sessions using
# the Casper kubeconfig. It is exported after the bootstrap, below, so terminals
# and cirrus-check see the same resolved value.

# The OOD session pod arrives with KUBECONFIG=/dev/null. Writing the session
# copy there means kubectl finds an empty config and silently authenticates as
# the pod's service account instead of as the user. Redirect to somewhere a file
# can actually live, and export it so Jupyter, code-server and every terminal
# they spawn agree on the path.
if [ -e "$KUBECONFIG" ] && [ ! -f "$KUBECONFIG" ]; then
    warn "KUBECONFIG=${KUBECONFIG} cannot hold a file (it is not a regular file)."
    warn "Using ${STATE_DIR}/kube/config for this session's kubeconfig instead."
    export KUBECONFIG="${STATE_DIR}/kube/config"
fi

# Terminals get their shell from $SHELL, and both jupyter_server_terminals and
# code-server fall back to "sh" when it is unset -- which is dash, which has no
# readline, so the arrow keys emit ^[[A instead of walking history. OOD's
# BYO-image app sets no SHELL at all, and a login shell of /bin/tcsh is common
# on this platform and is not in this image. Either way, land on a shell that
# exists here and can edit a line.
#
# Three things conspire here, and the obvious version of this code is wrong on
# all three:
#
#   1. When SHELL is absent from the environment, bash assigns it from the
#      passwd entry -- as a *shell* variable, never an exported one. So a guard
#      of the form "if SHELL is empty, set it" sees a healthy-looking value, does
#      nothing, and children still inherit no SHELL at all.
#   2. When that passwd lookup fails -- an arbitrary uid with no entry, which is
#      this image's whole premise, and nss_wrapper is not loaded yet when bash
#      starts -- bash falls back to SHELL=/bin/sh.
#   3. /bin/sh here is dash, which has no readline. It is perfectly executable
#      and completely unusable interactively: the arrow keys emit ^[[A instead of
#      walking history.
#
# So the test is "can this shell edit a line", not "does this file exist", and
# the export is unconditional. CIRRUS_SHELL overrides all of it, verbatim.
cirrus_shell="${CIRRUS_SHELL:-${SHELL:-}}"
if [ -z "${CIRRUS_SHELL:-}" ]; then
    case "$(basename -- "${cirrus_shell:-none}")" in
        bash|zsh|tcsh|csh|fish) ;;
        *) cirrus_shell="" ;;
    esac
fi
if [ -z "$cirrus_shell" ] || [ ! -x "$cirrus_shell" ]; then
    # /bin/sh is bash's own fallback, not a choice anyone made, so replacing it
    # is not worth a warning. A login shell of /bin/tcsh is a real setting that
    # this image cannot honour, and that is worth saying out loud.
    case "${SHELL:-}" in
        ''|/bin/sh) ;;
        *) warn "login shell ${SHELL} is not usable in this image; terminals will use /bin/bash" ;;
    esac
    cirrus_shell=/bin/bash
fi
SHELL="$cirrus_shell"
export SHELL

# Tee the bootstrap's own output to a file. In OOD this is otherwise only in the
# pod log, which is precisely what a workshop user in a browser cannot read --
# and it is the one place the real reason is written down.
CIRRUS_BOOTSTRAP_LOG="${STATE_DIR}/bootstrap.log"
export CIRRUS_BOOTSTRAP_LOG
: > "$CIRRUS_BOOTSTRAP_LOG" 2>/dev/null || true

if cirrus-kubeconfig-init 2> >(tee -a "$CIRRUS_BOOTSTRAP_LOG" >&2); then
    :
else
    rc=$?
    warn "cirrus-kubeconfig-init failed (exit ${rc}). Kubernetes access is NOT set up."
    warn "The session will still start. Fix the problem above, then run:"
    warn "    cirrus-kubeconfig-init"

    # With no file at $KUBECONFIG, client-go falls back to the pod's in-cluster
    # service account, and the user's first kubectl reports a Forbidden for
    # system:serviceaccount:<ns>:default -- an identity that has nothing to do
    # with their problem. Write a config whose credential plugin only ever fails,
    # with the real explanation, so the error arrives where they can act on it.
    #
    # The test is whether kubectl can do anything with what is there -- not
    # whether a file exists. A bootstrap that dies after copying leaves a config
    # that may have no current context at all, and kubectl treats that exactly
    # like a missing config: it falls back to the pod's in-cluster service
    # account. A copy that *does* resolve a context is left alone, because it
    # holds the user's real clusters and is still a usable fallback for them.
    if ! kubectl --kubeconfig "$KUBECONFIG" config current-context >/dev/null 2>&1; then
        warn "the session kubeconfig resolves no context; installing one that explains"
        warn "the problem rather than letting kubectl use the pod service account."
        if mkdir -p -- "$(dirname -- "$KUBECONFIG")" 2>/dev/null && cat > "$KUBECONFIG" <<GUARD
apiVersion: v1
kind: Config
clusters:
- name: cirrus-unconfigured
  cluster:
    server: https://cirrus-kubeconfig-not-configured.invalid
contexts:
- name: cirrus-unconfigured
  context:
    cluster: cirrus-unconfigured
    user: cirrus-unconfigured
current-context: cirrus-unconfigured
users:
- name: cirrus-unconfigured
  user:
    exec:
      apiVersion: client.authentication.k8s.io/v1beta1
      command: cirrus-no-credentials
      interactiveMode: Never
GUARD
        then
            chmod 0600 "$KUBECONFIG" 2>/dev/null || true
            warn "kubectl will explain this rather than silently using the pod's service account."
        fi
    fi
fi

# Now that the bootstrap has run and reported honestly which config it chose,
# publish that choice to everything the session spawns.
export CIRRUS_KUBECONFIG_SRC="${CIRRUS_KUBECONFIG_SRC:-$(cirrus-kubeconfig-src)}"
# The path every terminal's prompt hook holds KUBECONFIG to, so that a user's
# ~/.bashrc cannot point the workshop at some other cluster -- see
# /etc/cirrus/kubeconfig-guard.sh.
export CIRRUS_SESSION_KUBECONFIG="$KUBECONFIG"

# ---------------------------------------------------------------------------
# Proxy parameters. CIRRUS_PORT and CIRRUS_BASE_URL come from the OOD pod spec;
# the ENV defaults in the Dockerfile only exist so the image runs standalone.
# ---------------------------------------------------------------------------
PORT="${CIRRUS_PORT:-8080}"
BASE_URL="${CIRRUS_BASE_URL:-}"

# Jupyter behind OOD's /node/ proxy has to be told the prefix it lives under, and
# that prefix is /node/<nodeName>/<nodePort>/ -- neither of which exists until the
# pod is scheduled and its service assigned a NodePort. So it cannot come from the
# pod spec; an init container computes it and writes it here, and this reads it.
#
# Env wins if set, so local testing stays a one-liner.
if [ -z "$BASE_URL" ] && [ -n "${CIRRUS_BASE_URL_FILE:-}" ]; then
    if [ -r "$CIRRUS_BASE_URL_FILE" ]; then
        # Last path-looking line, not the whole file: the init container appends
        # to a configmap key, so a seeded comment or a second append would
        # otherwise be concatenated into a nonsense prefix.
        # `|| true`: an empty file -- which is exactly what a failed init container
        # leaves behind -- makes grep exit 1, and under pipefail + set -e that kills
        # the session silently instead of falling through to the warning below.
        BASE_URL="$(grep -oE '^[[:space:]]*/[^[:space:]]*' "$CIRRUS_BASE_URL_FILE" 2>/dev/null | tr -d '[:space:]' | tail -1 || true)"
        if [ -n "$BASE_URL" ]; then
            log "base URL read from ${CIRRUS_BASE_URL_FILE}: ${BASE_URL}"
        else
            warn "${CIRRUS_BASE_URL_FILE} is empty -- the init container that computes"
            warn "the base URL did not write one. Check:"
            warn "    kubectl logs \$POD -c add-baseurl-to-cfg"
            warn "Serving at / instead, which behind OOD's /node/ proxy renders as a"
            warn "blank page: every asset request goes to a path this server does not serve."
        fi
    else
        warn "CIRRUS_BASE_URL_FILE=${CIRRUS_BASE_URL_FILE} is not readable."
        warn "Serving at / instead. Behind OOD's /node/ proxy that yields a blank page,"
        warn "because every asset request will be sent to a path this server does not serve."
    fi
fi
[ -n "$BASE_URL" ] || BASE_URL="/"

log "mode=${MODE} port=${PORT} base_url=${BASE_URL} workdir=${CIRRUS_WORKDIR}"
log "start page: ${START_PAGE_PATH:-<none>}"

# ===========================================================================
# Servers
# ===========================================================================

case "$MODE" in
bootstrap)
    if [ "$#" -gt 0 ]; then
        exec "$@"
    fi
    log "bootstrap complete"
    log "  HOME               : ${HOME}"
    log "  CIRRUS_STATE_DIR   : ${STATE_DIR}"
    log "  CIRRUS_WORKDIR     : ${CIRRUS_WORKDIR}"
    log "  CIRRUS_PERSIST_DIR : ${CIRRUS_PERSIST_DIR}"
    log "  content repo       : ${CIRRUS_CONTENT_REPO:-<unset>} (${CIRRUS_CONTENT_BRANCH:-main})"
    log "  start page         : ${START_PAGE_PATH:-<none>}"
    log "  KUBECONFIG         : ${KUBECONFIG}"
    log "  user               : $(id -un 2>/dev/null || echo '<no passwd entry>') (uid $(id -u), gid $(id -g))"
    exit 0
    ;;
esac

# Every server is exec'd below, so it takes over this PID -- which is the one
# the watcher is told to stop once nobody has been connected for an hour.
/usr/local/bin/cirrus-idle-watch "$$" &

case "$MODE" in
jupyter)
    # OOD serves Jupyter through /node/<host>/<port>/, which forwards the whole
    # path, so the server has to be told the prefix it lives under -- that is
    # what CIRRUS_BASE_URL carries.
    args=(
        --ServerApp.ip=0.0.0.0
        --ServerApp.port="${PORT}"
        --ServerApp.port_retries=0
        --ServerApp.base_url="${BASE_URL}"
        --ServerApp.root_dir="${CIRRUS_WORKDIR}"
        --ServerApp.open_browser=False
        --ServerApp.quit_button=False
        # Behind a reverse proxy every request arrives from a non-local address
        # and carries the proxy's Origin, not the server's. allow_remote_access
        # lets it serve them at all; allow_origin is what the websocket origin
        # check consults, and without it /api/kernels/<id>/channels is refused
        # with a 403 and the notebook never gets a kernel.
        --ServerApp.allow_remote_access=True
        --ServerApp.allow_origin='*'
        --ServerApp.trust_xheaders=True
        # Terminals open a login shell so /etc/profile.d/cirrus.sh applies.
        --ServerApp.terminado_settings='{"shell_command":["/bin/bash","-l"]}'
    )

    # OOD authenticates the user before the proxy ever reaches this pod, so the
    # app-level token is off by default. CIRRUS_JUPYTER_AUTH=token restores it
    # for local testing, where nothing else is guarding the port.
    case "${CIRRUS_JUPYTER_AUTH:-none}" in
        none)
            args+=(
                --IdentityProvider.token=''
                --ServerApp.password=''
                --ServerApp.disable_check_xsrf=True
            )
            ;;
        token)
            log "CIRRUS_JUPYTER_AUTH=token: JupyterLab will require its own token"
            ;;
        *)
            warn "unrecognised CIRRUS_JUPYTER_AUTH='${CIRRUS_JUPYTER_AUTH}'; treating it as 'token'"
            ;;
    esac

    # Open the start page instead of an empty file browser. default_url is a
    # path under base_url, and /lab/tree/<p> resolves <p> against root_dir --
    # which is CIRRUS_WORKDIR, the directory the material was pulled into. A
    # start page outside it cannot be served at all, so it is dropped rather
    # than turned into a 404 on first load.
    #
    # It opens *rendered* because the image ships a defaultViewers override
    # pointing markdown at "Markdown Preview"; see the Dockerfile.
    if [ -n "$START_PAGE_PATH" ]; then
        case "$START_PAGE_PATH" in
            "${CIRRUS_WORKDIR}"/*)
                start_rel="${START_PAGE_PATH#"${CIRRUS_WORKDIR}"/}"
                args+=( --LabApp.default_url="/lab/tree/${start_rel}" )
                log "JupyterLab will open ${start_rel}"
                ;;
            *)
                warn "main page ${START_PAGE_PATH} is outside ${CIRRUS_WORKDIR},"
                warn "which is JupyterLab's root_dir, so it cannot be opened."
                ;;
        esac
    fi

    exec jupyter lab "${args[@]}"
    ;;

code)
    # code-server has no base-path setting for itself: it emits relative roots
    # and assumes it is mounted at /. OOD's /rnode/<host>/<port>/ proxy strips
    # the prefix, which is exactly that. --abs-proxy-base-path only fixes up
    # code-server's own /absproxy/<port> URLs, so it is passed just when a
    # prefix is actually in play.
    DATA_DIR="${STATE_DIR}/code-server/data"
    EXT_DIR="${CIRRUS_EXTENSIONS_DIR:-${STATE_DIR}/code-server/extensions}"
    mkdir -p "$DATA_DIR" "$EXT_DIR"

    # Seed the session's extension dir from the read-only system one, so the
    # YAML and Kubernetes extensions are present without a first-launch prompt
    # and the user can still install more of their own.
    SYS_EXT_DIR="${CIRRUS_SYS_EXTENSIONS_DIR:-/opt/cirrus/code-server-extensions}"
    if [ -d "$SYS_EXT_DIR" ] && [ -z "$(ls -A "$EXT_DIR" 2>/dev/null)" ]; then
        cp -a "${SYS_EXT_DIR}/." "${EXT_DIR}/" 2>/dev/null || \
            warn "could not seed extensions from ${SYS_EXT_DIR}"
    fi

    # JupyterLab hides dotfiles in its file browser; VS Code shows everything, so
    # the same GLADE home reads as a wall of .cache/.conda/.npm/.vscode-server
    # noise in one editor and a short list in the other. Seed VS Code's user
    # settings to match Jupyter, so switching editors does not change what the
    # home directory appears to contain.
    #
    # Written only when absent, so anything the user changes in-session survives.
    # The watcher and search excludes are here for a different reason: $HOME is
    # NFS, and letting VS Code watch and index every cache directory on GLADE is
    # slow for the user and unkind to the filer.
    USER_SETTINGS="${DATA_DIR}/User/settings.json"
    if [ ! -f "$USER_SETTINGS" ]; then
        mkdir -p -- "$(dirname -- "$USER_SETTINGS")"
        cat > "$USER_SETTINGS" <<'SETTINGS'
{
  "workbench.startupEditor": "STARTUP_EDITOR",
  "workbench.editorAssociations": {
    "START_PAGE_GLOB": "vscode.markdown.preview.editor"
  },
  "files.exclude": {
    "**/.*": true,
    "**/.github": false,
    "**/.gitignore": false,
    "**/.dockerignore": false
  },
  "files.watcherExclude": {
    "**/.cache/**": true,
    "**/.conda/**": true,
    "**/.npm/**": true,
    "**/.local/**": true,
    "**/.vscode-server/**": true,
    "**/node_modules/**": true
  },
  "search.exclude": {
    "**/.cache": true,
    "**/.conda": true,
    "**/.npm": true,
    "**/.local": true,
    "**/node_modules": true
  },
  "python.defaultInterpreterPath": "/opt/venv/bin/python3",
  "python-envs.globalSearchPaths": ["/opt"],
  "jupyter.kernels.excludePythonEnvironments": ["/bin/python3", "/usr/bin/python3"],
  "python.terminal.activateEnvironment": false,
  "python-envs.terminal.autoActivationType": "off",
  "jupyter.askForKernelRestart": false,
  "search.followSymlinks": false,
  "telemetry.telemetryLevel": "off"
}
SETTINGS
        # Substituted rather than written into the heredoc, which stays quoted so
        # that nothing else in the JSON is expanded.
        #
        # The glob makes the start page open in the Markdown preview -- the
        # equivalent of JupyterLab's defaultViewers override -- and is scoped by
        # path so that Markdown the user writes still opens as text. VS Code
        # matches a pattern containing a slash against the whole path. The
        # lessons need no association: they are notebooks, and both editors open
        # a notebook in a notebook editor already.
        #
        # "readme" is what opens the main page on launch. It is not a nicety: a
        # file passed to code-server positionally is *discarded*, and takes the
        # folder with it (routes/vscode.js keeps only the last positional entry,
        # and uses it only if it is a directory or a .code-workspace). Naming the
        # main page README.md and letting this setting find it is the one route
        # that works. It falls back to the welcome page if there is no readme, so
        # it is only set when one was actually installed.
        sed -i \
            -e "s|START_PAGE_GLOB|**/$(basename -- "$CIRRUS_WORKDIR")/${CIRRUS_START_PAGE}|" \
            -e "s|STARTUP_EDITOR|$([ -n "$START_PAGE_PATH" ] && echo readme || echo none)|" \
            "$USER_SETTINGS"
        # The two Python keys are about the notebook edition of the material.
        # ms-python.vscode-python-envs looks for environments in `.venv` under
        # the workspace and in python-envs.globalSearchPaths, and in nothing
        # else -- so /opt/venv goes undiscovered and the Jupyter extension
        # offers the system /bin/python3, which has no ipykernel. The search
        # path takes the *parent* of the environments, hence /opt rather than
        # /opt/venv, and the exclusion keeps the system interpreters out of the
        # kernel picker so a wrong pick is not on offer in the first place. The
        # kernel that should be used, "Python 3 (CIRRUS)", is the kernelspec the
        # image installs to /usr/local/share/jupyter.
        #
        # Terminal activation is off because there is nothing to activate:
        # /opt/venv/bin already leads PATH and VIRTUAL_ENV is set, in every
        # shell, by /etc/profile.d/cirrus.sh. Left on, the extension resolves
        # an environment before each new terminal shows its prompt, which is
        # seconds of waiting for a no-op.
        log "seeded VS Code settings at ${USER_SETTINGS} (dotfiles hidden, as in JupyterLab)"
    fi

    args=(
        --bind-addr "0.0.0.0:${PORT}"
        --auth none
        --disable-telemetry
        --disable-update-check
        --disable-workspace-trust
        --app-name "CIRRUS Workshop"
        --user-data-dir "$DATA_DIR"
        --extensions-dir "$EXT_DIR"
    )
    if [ "$BASE_URL" != "/" ]; then
        args+=(--abs-proxy-base-path "$BASE_URL")
    fi

    # The folder, and *only* the folder. Adding the main page here would be the
    # obvious thing and is actively wrong: code-server resolves the last
    # positional entry alone, and ignores it unless it is a directory or a
    # .code-workspace -- so a trailing file leaves the session with no folder
    # open at all. The main page is opened by workbench.startupEditor instead.
    if [ -n "$START_PAGE_PATH" ]; then
        log "VS Code will open ${CIRRUS_START_PAGE} as the folder's readme"
    fi

    exec /opt/code-server/bin/code-server "${args[@]}" "$CIRRUS_WORKDIR"
    ;;

learn)
    # A small FastAPI app: the lesson on the left, a terminal on the right. It
    # is served through OOD's /rnode/ proxy, which strips the prefix, and every
    # URL the page uses is relative -- so BASE_URL plays no part and there is no
    # init container for it. See /opt/cirrus/learn/app.py.
    #
    # Its one terminal is "$SHELL" -l in CIRRUS_WORKDIR, with this environment:
    # the shell resolved above, the session KUBECONFIG, and the isolation
    # variables -- the same as the other editors' terminals.
    export CIRRUS_LEARN_DIR="${CIRRUS_LEARN_DIR:-${CIRRUS_WORKDIR}}"
    if [ ! -d "$CIRRUS_LEARN_DIR" ]; then
        warn "CIRRUS_LEARN_DIR=${CIRRUS_LEARN_DIR} does not exist; the lesson list will be empty"
    fi
    log "learn: lessons from ${CIRRUS_LEARN_DIR}, terminal ${SHELL} -l in ${CIRRUS_WORKDIR}"

    exec /opt/cirrus/learn-venv/bin/python -m uvicorn app:app \
        --app-dir /opt/cirrus/learn \
        --host 0.0.0.0 \
        --port "${PORT}" \
        --no-access-log
    ;;
esac
