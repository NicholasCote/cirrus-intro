ARG UBUNTU_VERSION=24.04

ARG KUBECTL_VERSION=v1.35.7

ARG KUBELOGIN_VERSION=v0.2.19

ARG HELM_VERSION=v3.21.4
ARG ARGOCD_VERSION=v3.5.1
ARG STERN_VERSION=v1.34.0
ARG YQ_VERSION=v4.53.3
ARG CODE_SERVER_VERSION=4.133.0

ARG JUPYTERLAB_VERSION=4.6.3
ARG NOTEBOOK_VERSION=7.6.2
ARG JUPYTERLAB_GIT_VERSION=0.54.1
ARG IPYKERNEL_VERSION=7.3.0
ARG NBGITPULLER_VERSION=1.3.0
ARG PYYAML_VERSION=6.0.3
ARG KUBERNETES_PY_VERSION=36.0.3
ARG REQUESTS_VERSION=2.34.2

# learn mode: the lesson + terminal app (learn/app.py), in a venv of its own so
# none of it lands in the notebook kernel's environment, and the xterm.js it
# serves, vendored so the page loads nothing from a CDN.
ARG FASTAPI_VERSION=0.170.0
ARG UVICORN_VERSION=0.58.0
ARG MARKDOWN_IT_VERSION=4.4.0
ARG NH3_VERSION=0.3.8
ARG XTERM_VERSION=6.0.0
ARG XTERM_FIT_VERSION=0.11.0
ARG XTERM_WEB_LINKS_VERSION=0.12.0

ARG EXT_YAML_VERSION=1.25.2026081408
ARG EXT_K8S_VERSION=1.4.1

ARG EXT_JUPYTER_VERSION=2025.9.1
ARG EXT_PYTHON_VERSION=2026.4.0

# pet (python-environment-tools), the native interpreter locator the Python
# extensions need. Pinned to the last pet commit before the vscode-python-envs
# release the Python extension pulls in -- currently 1.42.0. That dependency is
# not pinned: --install-extension takes the newest on Open VSX, so check the
# python-envs directory name in the image when bumping this. See the `pet` stage.
ARG RUST_VERSION=1.99
ARG PET_COMMIT=02dd29e49e3c71d4ec06e1072d6331494a12e01d

FROM ubuntu:${UBUNTU_VERSION} AS tools

ARG KUBECTL_VERSION
ARG KUBELOGIN_VERSION
ARG HELM_VERSION
ARG ARGOCD_VERSION
ARG STERN_VERSION
ARG YQ_VERSION
ARG CODE_SERVER_VERSION
ARG XTERM_VERSION
ARG XTERM_FIT_VERSION
ARG XTERM_WEB_LINKS_VERSION

ARG TARGETARCH=amd64

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl unzip tar gzip \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /dl
RUN mkdir -p /out/bin

# kubectl
RUN set -eu; \
    curl -fsSL -o kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl"; \
    install -m 0755 kubectl /out/bin/kubectl

# kubelogin -- ships as a zip with the binary at bin/linux_<arch>/kubelogin
RUN set -eu; \
    curl -fsSL -o kubelogin.zip "https://github.com/Azure/kubelogin/releases/download/${KUBELOGIN_VERSION}/kubelogin-linux-${TARGETARCH}.zip"; \
    unzip -q kubelogin.zip; \
    install -m 0755 "bin/linux_${TARGETARCH}/kubelogin" /out/bin/kubelogin

# helm
RUN set -eu; \
    curl -fsSL -o helm.tgz "https://get.helm.sh/helm-${HELM_VERSION}-linux-${TARGETARCH}.tar.gz"; \
    tar -xzf helm.tgz; \
    install -m 0755 "linux-${TARGETARCH}/helm" /out/bin/helm

# argocd
RUN set -eu; \
    curl -fsSL -o argocd "https://github.com/argoproj/argo-cd/releases/download/${ARGOCD_VERSION}/argocd-linux-${TARGETARCH}"; \
    install -m 0755 argocd /out/bin/argocd

# stern -- asset name carries the version without the leading v
RUN set -eu; \
    v="${STERN_VERSION#v}"; \
    curl -fsSL -o stern.tgz "https://github.com/stern/stern/releases/download/${STERN_VERSION}/stern_${v}_linux_${TARGETARCH}.tar.gz"; \
    tar -xzf stern.tgz stern; \
    install -m 0755 stern /out/bin/stern

# yq (mikefarah)
RUN set -eu; \
    curl -fsSL -o yq "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${TARGETARCH}"; \
    install -m 0755 yq /out/bin/yq

# code-server -- installed as a tree, not a single binary
RUN set -eu; \
    mkdir -p /out/code-server; \
    curl -fsSL -o code-server.tgz "https://github.com/coder/code-server/releases/download/v${CODE_SERVER_VERSION}/code-server-${CODE_SERVER_VERSION}-linux-${TARGETARCH}.tar.gz"; \
    tar -xzf code-server.tgz -C /out/code-server --strip-components=1

# xterm.js and its fit and web-links addons for learn mode, from the npm
# registry tarballs. The UMD builds, so the page needs no bundler: they define
# Terminal, FitAddon and WebLinksAddon.
RUN set -eu; \
    mkdir -p /out/xterm xterm fit links; \
    curl -fsSL "https://registry.npmjs.org/@xterm/xterm/-/xterm-${XTERM_VERSION}.tgz" | tar -xz -C xterm --strip-components=1; \
    curl -fsSL "https://registry.npmjs.org/@xterm/addon-fit/-/addon-fit-${XTERM_FIT_VERSION}.tgz" | tar -xz -C fit --strip-components=1; \
    install -m 0644 xterm/lib/xterm.js xterm/css/xterm.css fit/lib/addon-fit.js /out/xterm/; \
    install -m 0644 xterm/package.json /out/xterm/xterm.package.json; \
    install -m 0644 fit/package.json /out/xterm/addon-fit.package.json; \
    curl -fsSL "https://registry.npmjs.org/@xterm/addon-web-links/-/addon-web-links-${XTERM_WEB_LINKS_VERSION}.tgz" | tar -xz -C links --strip-components=1; \
    install -m 0644 links/lib/addon-web-links.js /out/xterm/; \
    install -m 0644 links/package.json /out/xterm/addon-web-links.package.json

# ==========================================================================
# pet -- built from source because nothing ships it for code-server.
#
# The Python extensions resolve every interpreter through
# python-env-tools/bin/pet inside the extension directory. Microsoft bundles it
# only in the platform-specific VSIX builds on its own marketplace; Open VSX,
# where code-server installs from, carries the universal builds alone, which
# leave it out, and the pet repo publishes no binaries. Without it nothing
# resolves -- "Default interpreter path '/opt/venv/bin/python3' could not be
# resolved" -- and every new terminal stalls while the extension tries to
# activate an environment it cannot find.
# ==========================================================================
FROM docker.io/library/rust:${RUST_VERSION}-slim-bookworm AS pet

ARG PET_COMMIT

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    git init -q /src; \
    cd /src; \
    git fetch -q --depth 1 https://github.com/microsoft/python-environment-tools.git "${PET_COMMIT}"; \
    git checkout -q FETCH_HEAD; \
    cargo build --release --locked --bin pet; \
    mkdir -p /out; \
    install -m 0755 -s target/release/pet /out/pet

# ==========================================================================
# runtime -- the image itself. Single stage: the throwaway `tools` stage above
# keeps the download archives out of it, and there is nothing else to derive.
# ==========================================================================
FROM ubuntu:${UBUNTU_VERSION} AS runtime

ARG KUBECTL_VERSION
ARG KUBELOGIN_VERSION
ARG HELM_VERSION
ARG ARGOCD_VERSION
ARG STERN_VERSION
ARG YQ_VERSION
ARG CODE_SERVER_VERSION
ARG JUPYTERLAB_VERSION
ARG NOTEBOOK_VERSION
ARG JUPYTERLAB_GIT_VERSION
ARG IPYKERNEL_VERSION
ARG NBGITPULLER_VERSION
ARG PYYAML_VERSION
ARG KUBERNETES_PY_VERSION
ARG REQUESTS_VERSION
ARG FASTAPI_VERSION
ARG UVICORN_VERSION
ARG MARKDOWN_IT_VERSION
ARG NH3_VERSION
ARG XTERM_VERSION
ARG XTERM_FIT_VERSION
ARG XTERM_WEB_LINKS_VERSION
ARG EXT_YAML_VERSION
ARG EXT_K8S_VERSION
ARG EXT_JUPYTER_VERSION
ARG EXT_PYTHON_VERSION

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8

# libnss-wrapper is here for the arbitrary-uid case: the runtime uid has no
# /etc/passwd entry, and anything that calls getpwuid() (git, ssh, some shells)
# fails on the lookup. The entrypoint LD_PRELOADs it over a writable copy of
# /etc/passwd. Everything else is workshop tooling.
RUN DEBIAN_FRONTEND=noninteractive apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get -y upgrade \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bash-completion \
        ca-certificates \
        curl \
        git \
        jq \
        less \
        libnss-wrapper \
        nano \
        openssh-client \
        procps \
        python3 \
        python3-venv \
        rsync \
        tcsh \
        tree \
        unzip \
        vim \
        wget \
        zsh \
    && rm -rf /var/lib/apt/lists/*

# Kubernetes tooling and code-server, root-owned and world-executable.
COPY --from=tools --chmod=0755 /out/bin/ /usr/local/bin/
COPY --from=tools /out/code-server/ /opt/code-server/
RUN chmod -R a+rX /opt/code-server

# --------------------------------------------------------------------------
# Python. A root-owned venv at /opt/venv on PATH -- no conda, no per-user
# prefix, nothing that wants chowning. PIP_USER is forced off here as well as
# in the entrypoint so that a `pip install` inside the image can never land in
# the user's shared $HOME/.local (which Casper and Derecho also read).
# --------------------------------------------------------------------------
ENV VIRTUAL_ENV=/opt/venv \
    PATH=/opt/venv/bin:/opt/code-server/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
    PIP_USER=false \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

RUN set -eu; \
    python3 -m venv /opt/venv; \
    /opt/venv/bin/pip install --upgrade pip setuptools wheel; \
    /opt/venv/bin/pip install \
        "jupyterlab==${JUPYTERLAB_VERSION}" \
        "notebook==${NOTEBOOK_VERSION}" \
        "jupyterlab-git==${JUPYTERLAB_GIT_VERSION}" \
        "ipykernel==${IPYKERNEL_VERSION}" \
        "nbgitpuller==${NBGITPULLER_VERSION}" \
        "pyyaml==${PYYAML_VERSION}" \
        "kubernetes==${KUBERNETES_PY_VERSION}" \
        "requests==${REQUESTS_VERSION}"; \
    chmod -R a+rX /opt/venv; \
    # Only needed to bootstrap the venv above, and years behind what the venv
    # ended up with (pip 24.0 / setuptools 68.1.2 vs pip 26.x / setuptools 84.x).
    # Dead weight that scanners correctly report.
    rm -rf /usr/share/python-wheels

# --------------------------------------------------------------------------
# The IPython kernelspec, installed to /usr/local rather than into the venv.
#
# --prefix=/opt/venv is the obvious choice and only works in JupyterLab, which
# searches sys.prefix. VS Code's Jupyter extension does not: it scans
# $JUPYTER_PATH, the user data dir, /usr/local/share/jupyter and
# /usr/share/jupyter, and the prefix of each interpreter the *Python* extension
# managed to discover. It never discovers /opt/venv -- ms-python.vscode-python-envs
# searches only `.venv` in the workspace plus python-envs.globalSearchPaths --
# so the kernelspec was invisible there, and opening a notebook fell back to the
# system /bin/python3, which has no ipykernel:
#
#   Running cells with 'Python 3.12.3' requires the ipykernel package.
#
# /usr/local/share/jupyter is on both editors' search paths, so one kernelspec
# now serves both. argv still points at /opt/venv/bin/python, which is where
# ipykernel actually lives.
# --------------------------------------------------------------------------
RUN set -eu; \
    /opt/venv/bin/python -m ipykernel install \
        --prefix=/usr/local --name python3 --display-name "Python 3 (CIRRUS)"; \
    # The ipykernel wheel ships a "Python 3 (ipykernel)" kernelspec of its own
    # into sys.prefix, and sys.prefix outranks /usr/local in jupyter_path -- so
    # left in place it shadows the one just installed and JupyterLab offers the
    # stock name. Installing with --prefix=/opt/venv used to overwrite it; now
    # that the spec lives where VS Code can see it, the stock one has to go.
    rm -rf /opt/venv/share/jupyter/kernels/python3; \
    chmod -R a+rX /usr/local/share/jupyter

# --------------------------------------------------------------------------
# learn mode (entrypoint.sh learn): a lesson beside a terminal. Its own venv,
# not /opt/venv, so FastAPI and friends never appear in -- or conflict with --
# the environment the notebooks run in.
# --------------------------------------------------------------------------
#
# --without-pip, installed into by /opt/venv's pip: ensurepip needs the wheels in
# /usr/share/python-wheels, which the step above deletes. It also leaves no pip
# here for anyone to `pip install` into the app's environment by accident.
RUN set -eu; \
    python3 -m venv --without-pip /opt/cirrus/learn-venv; \
    /opt/venv/bin/pip --python /opt/cirrus/learn-venv/bin/python install \
        "fastapi==${FASTAPI_VERSION}" \
        "uvicorn[standard]==${UVICORN_VERSION}" \
        "markdown-it-py==${MARKDOWN_IT_VERSION}" \
        "nh3==${NH3_VERSION}"; \
    chmod -R a+rX /opt/cirrus/learn-venv

COPY learn/ /opt/cirrus/learn/
COPY --from=tools /out/xterm/ /opt/cirrus/learn/static/vendor/
# Demo lessons for learn mode, used with CIRRUS_LEARN_DIR=/opt/cirrus/learn-demo.
COPY learn-demo/ /opt/cirrus/learn-demo/

# Holds every kernel to the session kubeconfig, as the prompt hook does for
# terminals. See the file.
COPY --chmod=0644 etc/ipython/ipython_kernel_config.py /opt/venv/etc/ipython/ipython_kernel_config.py

# --------------------------------------------------------------------------
# code-server extensions, pre-installed into a system directory so nobody is
# prompted on first launch. The entrypoint seeds a writable per-session copy
# from here, so users can still add extensions of their own.
# --------------------------------------------------------------------------
ENV CIRRUS_SYS_EXTENSIONS_DIR=/opt/cirrus/code-server-extensions

RUN set -eu; \
    mkdir -p "${CIRRUS_SYS_EXTENSIONS_DIR}"; \
    /opt/code-server/bin/code-server \
        --user-data-dir /tmp/build-code-user-data \
        --extensions-dir "${CIRRUS_SYS_EXTENSIONS_DIR}" \
        --disable-telemetry --disable-update-check \
        --install-extension "redhat.vscode-yaml@${EXT_YAML_VERSION}" \
        --install-extension "ms-kubernetes-tools.vscode-kubernetes-tools@${EXT_K8S_VERSION}" \
        --install-extension "ms-python.python@${EXT_PYTHON_VERSION}" \
        --install-extension "ms-toolsai.jupyter@${EXT_JUPYTER_VERSION}"; \
    rm -rf /tmp/build-code-user-data; \
    chmod -R a+rX "${CIRRUS_SYS_EXTENSIONS_DIR}"

# The interpreter locator the universal Python extension builds leave out; see
# the `pet` stage. python-envs looks for it in its own directory first, so it
# goes there. The extension directory carries the version, hence the glob, and
# the test fails the build if the extension ever stops being pulled in.
COPY --from=pet /out/pet /tmp/pet
RUN set -eu; \
    envs_dir="$(ls -d "${CIRRUS_SYS_EXTENSIONS_DIR}"/ms-python.vscode-python-envs-* | head -1)"; \
    test -d "$envs_dir"; \
    install -D -m 0755 /tmp/pet "${envs_dir}/python-env-tools/bin/pet"; \
    rm -f /tmp/pet; \
    "${envs_dir}/python-env-tools/bin/pet" --help >/dev/null

# --------------------------------------------------------------------------
# JupyterLab settings shipped with the image.
#
# The introduction material is Markdown, and Markdown is the one format that
# renders in *both* editors -- a notebook would only work in JupyterLab, since
# code-server here has no Jupyter extension. But JupyterLab's default viewer for
# .md is the plain text editor, so without this the start page opens as source
# and the links between pages are not clickable.
#
# overrides.json under <sys-prefix>/share/jupyter/lab/settings is the
# system-wide settings layer: it applies to every user, needs no writable
# JUPYTER_CONFIG_DIR, and is still overridable per-user from the Settings
# editor. A user who wants to edit a page can still right-click -> Open With ->
# Editor.
#
# printf rather than a heredoc: a RUN heredoc needs a `# syntax=` frontend
# directive, and this image deliberately does not pin one.
# --------------------------------------------------------------------------
RUN set -eu; \
    mkdir -p /opt/venv/share/jupyter/lab/settings; \
    printf '%s\n' \
      '{' \
      '  "@jupyterlab/docmanager-extension:plugin": {' \
      '    "defaultViewers": { "markdown": "Markdown Preview" }' \
      '  }' \
      '}' \
      > /opt/venv/share/jupyter/lab/settings/overrides.json; \
    chmod 0444 /opt/venv/share/jupyter/lab/settings/overrides.json

# --------------------------------------------------------------------------
# Shell completion. Generated at build time into /etc/bash_completion.d so a
# login shell does not pay to regenerate it, and wired up (including the `k`
# alias) by /etc/profile.d/cirrus.sh.
# --------------------------------------------------------------------------
RUN set -eu; \
    mkdir -p /etc/bash_completion.d; \
    kubectl completion bash    > /etc/bash_completion.d/kubectl; \
    helm completion bash       > /etc/bash_completion.d/helm; \
    argocd completion bash     > /etc/bash_completion.d/argocd; \
    stern --completion bash    > /etc/bash_completion.d/stern; \
    chmod a+r /etc/bash_completion.d/*

RUN set -eu; \
    mkdir -p /usr/local/share/zsh/site-functions; \
    kubectl completion zsh > /usr/local/share/zsh/site-functions/_kubectl; \
    helm completion zsh    > /usr/local/share/zsh/site-functions/_helm; \
    argocd completion zsh  > /usr/local/share/zsh/site-functions/_argocd; \
    stern --completion zsh > /usr/local/share/zsh/site-functions/_stern; \
    chmod a+r /usr/local/share/zsh/site-functions/*

COPY --chmod=0644 etc/profile.d/cirrus.sh /etc/profile.d/cirrus.sh
COPY --chmod=0644 etc/profile.d/cirrus.csh /etc/profile.d/cirrus.csh
COPY --chmod=0644 etc/cirrus/kubeconfig-guard.sh etc/cirrus/kubeconfig-guard.csh /etc/cirrus/

# zsh does not read /etc/profile.d at all. /etc/zsh/zshenv is read by every zsh,
# so the CIRRUS environment is sourced there (cirrus.sh is POSIX-compatible in
# everything except its bash-only completion block, which is guarded on
# BASH_VERSION), and completion is initialised for interactive shells only.
RUN set -eu; \
    mkdir -p /etc/zsh; \
    { \
      echo '# CIRRUS workshop environment'; \
      echo 'if [ -r /etc/profile.d/cirrus.sh ]; then emulate sh -c ". /etc/profile.d/cirrus.sh"; fi'; \
    } >> /etc/zsh/zshenv; \
    { \
      echo '# CIRRUS workshop: completion for the workshop tools, plus the k alias'; \
      echo 'fpath=(/usr/local/share/zsh/site-functions $fpath)'; \
      echo 'autoload -Uz compinit && compinit -u'; \
      echo 'alias k=kubectl'; \
      echo 'compdef k=kubectl'; \
      echo 'if [ -r /etc/cirrus/kubeconfig-guard.sh ]; then . /etc/cirrus/kubeconfig-guard.sh; fi'; \
    } >> /etc/zsh/zshrc

# tcsh gets the environment but not completion: kubectl and friends emit bash and
# zsh completions only, and hand-writing tcsh `complete` rules for them is a
# maintenance burden nobody asked for.
#
# /etc/csh.cshrc, not /etc/csh.login: cshrc is read by every csh invocation,
# login or not, and code-server's terminals are non-login. Wiring this into
# csh.login gave tcsh users in VS Code no CIRRUS environment at all.
RUN set -eu; \
    { \
      echo '# CIRRUS workshop environment (paths and per-session dirs)'; \
      echo 'if ( -r /etc/profile.d/cirrus.csh ) source /etc/profile.d/cirrus.csh'; \
    } >> /etc/csh.cshrc

# Jupyter and code-server terminals open interactive non-login shells, which
# read /etc/bash.bashrc and never /etc/profile.d. cirrus.sh is idempotent and
# assigns only with ${VAR:-default}, so sourcing it from both is safe.
RUN printf '\n# CIRRUS workshop environment (interactive non-login shells)\nif [ -r /etc/profile.d/cirrus.sh ]; then . /etc/profile.d/cirrus.sh; fi\n' \
      >> /etc/bash.bashrc

COPY --chmod=0755 bin/ /usr/local/bin/

# Per-lab cirrus-check modules (lab<N>.sh). Sourced, not executed.
COPY --chmod=0644 labs/ /opt/cirrus/labs/

# --------------------------------------------------------------------------
# Resolved versions, recorded once at build time. cirrus-versions prints this
# file; `cirrus-versions --check` re-runs each binary and diffs against it.
# --------------------------------------------------------------------------
RUN set -eu; \
    mkdir -p /opt/cirrus/labs; \
    { \
      echo "# CIRRUS workshop image -- resolved tool versions"; \
      echo "# name<TAB>expected version"; \
      printf 'kubectl\t%s\n'      "${KUBECTL_VERSION}"; \
      printf 'kubelogin\t%s\n'    "${KUBELOGIN_VERSION}"; \
      printf 'helm\t%s\n'         "${HELM_VERSION}"; \
      printf 'argocd\t%s\n'       "${ARGOCD_VERSION}"; \
      printf 'stern\t%s\n'        "${STERN_VERSION}"; \
      printf 'yq\t%s\n'           "${YQ_VERSION}"; \
      printf 'code-server\t%s\n'  "${CODE_SERVER_VERSION}"; \
      printf 'jupyterlab\t%s\n'   "${JUPYTERLAB_VERSION}"; \
      printf 'notebook\t%s\n'     "${NOTEBOOK_VERSION}"; \
      printf 'jupyterlab-git\t%s\n' "${JUPYTERLAB_GIT_VERSION}"; \
      printf 'ipykernel\t%s\n'    "${IPYKERNEL_VERSION}"; \
    printf 'nbgitpuller\t%s\n'  "${NBGITPULLER_VERSION}"; \
      printf 'pyyaml\t%s\n'       "${PYYAML_VERSION}"; \
      printf 'kubernetes\t%s\n'   "${KUBERNETES_PY_VERSION}"; \
      printf 'requests\t%s\n'     "${REQUESTS_VERSION}"; \
      printf 'learn:fastapi\t%s\n'        "${FASTAPI_VERSION}"; \
      printf 'learn:uvicorn\t%s\n'        "${UVICORN_VERSION}"; \
      printf 'learn:markdown-it-py\t%s\n' "${MARKDOWN_IT_VERSION}"; \
      printf 'learn:nh3\t%s\n'            "${NH3_VERSION}"; \
      printf 'learn:xterm\t%s\n'          "${XTERM_VERSION}"; \
      printf 'learn:addon-fit\t%s\n'      "${XTERM_FIT_VERSION}"; \
      printf 'learn:addon-web-links\t%s\n' "${XTERM_WEB_LINKS_VERSION}"; \
      printf 'ext:redhat.vscode-yaml\t%s\n' "${EXT_YAML_VERSION}"; \
      printf 'ext:ms-kubernetes-tools.vscode-kubernetes-tools\t%s\n' "${EXT_K8S_VERSION}"; \
      printf 'ext:ms-python.python\t%s\n' "${EXT_PYTHON_VERSION}"; \
      printf 'ext:ms-toolsai.jupyter\t%s\n' "${EXT_JUPYTER_VERSION}"; \
    } > /opt/cirrus/versions.txt; \
    lib="$(ldconfig -p | awk -F'=> ' '/libnss_wrapper/ {print $2; exit}' | tr -d ' ')"; \
    if [ -z "$lib" ] || [ ! -r "$lib" ]; then \
        lib="$(find /usr/lib /lib -name 'libnss_wrapper.so*' -print -quit 2>/dev/null)"; \
    fi; \
    test -n "$lib" && test -r "$lib"; \
    echo "$lib" > /opt/cirrus/nss_wrapper_lib; \
    chmod -R a+rX /opt/cirrus

# --------------------------------------------------------------------------
# Runtime defaults.
# --------------------------------------------------------------------------
# Defaults exist so the image runs standalone for local testing and CI. In the
# OOD path submit.yml.erb overrides them; pod-spec env is inherited by the
# entrypoint and every process it spawns.
#
# CIRRUS_PORT     8080 matches the fixed containerPort/NodePort of the existing
#                 CIRRUS OOD apps.
# CIRRUS_BASE_URL "/" is correct behind OOD's /rnode/ proxy, which strips the
#                 prefix. Jupyter is served through /node/, which does not, so
#                 the erb's init container computes /node/<host>/<nodePort>/
#                 and passes it in here.
# KUBECONFIG      the session's working copy, mutated freely. Never the user's.
#
# CIRRUS_KUBECONFIG_SRC is deliberately not set: cirrus-kubeconfig-src searches
# $HOME, which is only known at runtime. There is no kubeconfig in the image at
# all: cirrus-kubeconfig-init fetches the current one at launch (default
# https://s3.k8s.ucar.edu:5443/cirrus-config/kubeconfig, CIRRUS_KUBECONFIG_URL
# overrides), because that endpoint is on the UCAR network and a builder is not.
# CIRRUS_BASE_URL is deliberately NOT set here. The entrypoint defaults it to "/"
# on its own, and an ENV value of "/" is indistinguishable from an operator saying
# "serve at the root" -- which suppressed CIRRUS_BASE_URL_FILE entirely and left
# Jupyter serving at / behind a /node/ proxy, i.e. a blank page.
# CIRRUS_CONTENT_REPO is the git repository the material is pulled from at
# startup; it is not baked in here because it is a deployment choice, and
# submit.yml.erb sets it. Empty means "nothing to pull", which
# cirrus-content-pull reports rather than failing silently.
# CIRRUS_START_PAGE is the main page, relative to CIRRUS_WORKDIR, and is README.md
# because that is the only filename code-server can be made to open on launch --
# see the code branch of the entrypoint. CIRRUS_WORKDIR is deliberately not set
# here: it defaults to $HOME/cirrus-intro, and $HOME is only known at runtime.
ENV CIRRUS_PORT=8080 \
    CIRRUS_STATE_DIR=/tmp/cirrus \
    KUBECONFIG=/tmp/cirrus/kube/config \
    CIRRUS_JUPYTER_AUTH=none \
    CIRRUS_CONTENT_BRANCH=main \
    CIRRUS_START_PAGE=README.md

EXPOSE 8080

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["jupyter"]
