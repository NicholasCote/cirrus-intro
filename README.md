# CIRRUS Workshop

An Open OnDemand app that launches a Kubernetes workshop session — JupyterLab,
VS Code, or the lesson-plus-terminal **Learn** mode (a test version), chosen on
the form — plus the container image it runs.

**The repository root is the OOD app root.** OOD looks for `manifest.yml`,
`form.yml`, `submit.yml.erb` and `template/` there and nowhere else; nested in a
subdirectory it reports *"Manifest is missing, add a title and description"*,
which reads like a broken manifest rather than a misplaced one.

```
manifest.yml            app name, category, description
form.yml                editor, shell, working dir, cpu, memory, hours (hidden: 24)
submit.yml.erb          pod spec: image, env, mounts, init containers
view.html.erb           the Connect button (picks /node/ vs /rnode/)
info.md.erb             session card: which editor and shell were chosen
template/               required by Batch Connect; empty, since submit.yml.erb
                        uses the built-in "basic" template
cirrus-workshop-image/  the image this app launches -- own README, own Dockerfile
.github/workflows/      builds and pushes that image to Harbor on a date tag
```

`cirrus-workshop-image/` and `.github/` are ignored by OOD, so the app and the
image it launches version together.

## The one structural decision

OOD ships two proxies and they are **not** interchangeable:

| proxy | behaviour | who needs it |
| --- | --- | --- |
| `/node/HOST/PORT/` | forwards the whole path, prefix included | JupyterLab, told the prefix via `CIRRUS_BASE_URL_FILE` |
| `/rnode/HOST/PORT/` | strips the prefix | code-server, which has no base-path setting and emits relative roots; and the Learn app, whose page uses only relative URLs |

Cross them and the session comes up **blank** rather than erroring.

`view.html.erb` builds that URL, and it cannot see the launch form: its binding
has the connection info and the keys of `<pod>-secret`, nothing else.
(`info.md.erb` *can* see the form via `user_context` — a different binding — which
is why the editor is shown on the card but cannot be read by the button.)

So `add-proxy-to-secret` writes `proxy=node|rnode` into the pod's Secret, which
the kubernetes adapter surfaces to the view. It also writes `mode=jupyter|code|learn`,
which is used only to label the `/rnode/` button "VS Code" or "Learn". A session
without it gets the VS Code label. If that key is ever missing the view
offers both buttons with an explanation rather than raising and leaving the user
no way in.

## Why an init container computes the base URL

JupyterLab must know it is serving under `/node/<nodeName>/<nodePort>/`. The node
name is only known once the pod is scheduled and the NodePort once the service is
created, so neither can be written into the pod spec. `add-baseurl-to-cfg`
computes it with `kubectl` and appends it to a configmap file the container reads
via `CIRRUS_BASE_URL_FILE`. The image takes the last path-looking line of that
file, so a re-append cannot produce a nonsense prefix.

That init container is only added for the Jupyter path — code-server needs none of
it.

## What the app sets, and what it deliberately does not

Set, because OOD knows them for certain and the container does not:

* `CIRRUS_NAMESPACE=ood-<user>` — otherwise the image infers it from `$USER` and
  warns on every line that it guessed.
* `CIRRUS_CONTEXT=mlc1` — so a kubeconfig with several contexts can never resolve
  to the wrong cluster.
* `CIRRUS_SHELL` — from the form; the image falls back to bash if it is not
  installed rather than handing out a session with no usable terminal.

**Not** set: `CIRRUS_KUBECONFIG_SRC`. Left alone, the image first fetches the
current CIRRUS kubeconfig from `https://s3.k8s.ucar.edu:5443/cirrus-config/kubeconfig`
into `~/.kube/cirrus-config`, then searches `~/.kube/cirrus-config`, then
`~/.kube/config`, and takes the first that can actually work in a container.
Setting it here would skip that fetch, so a CA rotation would leave sessions with
whatever stale file the setting names.

No `/etc/passwd` configmap either, unlike the other CIRRUS OOD apps: the image
handles an unknown uid itself with `nss_wrapper`.

## What the session opens

Not an empty file browser. The workshop material lives in its own repository,
<https://github.com/NicholasCote/cirrus-intro-content>, and `cirrus-content-pull`
installs it into `$CIRRUS_WORKDIR` (`~/cirrus-intro` by default) at startup.
Both editors open that directory and its `README.md` — which links to the eleven
lessons and the troubleshooting page. One directory holds the material and
whatever the lessons have you write; nbgitpuller is what refreshes the pages
without touching either.

The lessons are in delivery order: orientation (what CIRRUS is, the two sites,
when to use it, how to get access), then containers, Kubernetes, Helm and Argo CD,
then the platform services — secrets, storage, GitHub Actions, observability, and
the specialized workloads (Jupyter, FaaS, MPI, LLM).

Every lesson is a **notebook**, committed as `.ipynb` and edited as one — there
is no Markdown edition and nothing generates one. That is what makes a lesson
editable in place: run it or annotate it and your copy is kept across sessions,
where the old read-only `.md` was replaced every launch. They are runnable in
both editors, which needed `ms-toolsai.jupyter` and `ms-python.python` added to
code-server, since its built-in notebook support renders but cannot execute.
Pages 6 to 10 and troubleshooting are reference material, so they are mostly
prose with few or no cells to run. `jupyter nbconvert --to markdown` is there for
anyone who wants a page as text.

Nothing about that is in this app's files: the material, the copies, and the two
editors' "open this file, rendered" settings are all the image's business, and are
documented in
[`cirrus-workshop-image/README.md`](cirrus-workshop-image/README.md#the-introduction-material)
— including why the main page has to be called `README.md` for code-server's sake.
The one thing worth knowing from here is that it degrades: a read-only `$HOME`, or
a `README.md` the user already had, costs the main page and nothing else, and
`cirrus-intro` in a terminal reads the material either way.

`working_dir` on the launch form is where both copies land, since it is where the
editor opens. Someone who points it at a directory that already has an `cirrus-intro/`
or a `README.md` of their own keeps theirs and gets a warning.

## Assumptions to verify on first launch

Two things are load-bearing and cannot be checked from outside a real session:

1. **The pod's service account can `get pods` and `get services` in its own
   namespace**, and `patch` its Secret. The Jupyter BYO-image app already relies on
   the first for exactly the same computation. If the RBAC is not there, the base
   URL comes up empty (Jupyter serves at `/`, page blank, and the entrypoint logs a
   warning saying so) and the proxy key is missing (the view offers both buttons).
   Both degrade rather than crash — check `kubectl logs <pod> -c add-baseurl-to-cfg`.
2. **This OOD version surfaces non-`password` Secret keys to `view.html.erb`.**
   The other CIRRUS apps get `password` this way and their comments say every key
   is exposed; `proxy` is the same mechanism with a different key.

## First-run check

In a session terminal:

```bash
cirrus-check        # 20 checks: kubeconfig, isolation, shell, identity, authorization
kubectl get pods    # device-code sign-in on the first call, then cached
cirrus-intro        # the material, if the start page did not open
```
