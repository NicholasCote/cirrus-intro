# Run and Copy

## A first command

Press **Run**. The command is typed into the terminal on the right and run
there, exactly as if you had typed it.

```bash
echo "Hello from $(hostname), working in $(pwd)"
```

A block can hold more than one line. They run together, top to bottom:

```bash
whoami
kubectl config current-context
kubectl config view --minify -o jsonpath='{..namespace}'; echo
```

## Signing in to the cluster

The first `kubectl` call that talks to the cluster asks you to sign in. A link
and a code appear in the terminal: click the link, then double-click the code
and press `Ctrl+C` to copy it. Paste it on the sign-in page, and the command
carries on. Later calls in this session reuse the sign-in.

```bash
kubectl get pods
```

## Commands to copy, not run

Some commands should not be run exactly as written. This one watches for
changes and keeps running until you stop it, so it has **Copy** only. In this
terminal `Ctrl+C` copies and `Ctrl+V` pastes, as on the rest of the page;
**`Ctrl+Shift+C`** is what stops a running command:

```bash norun
kubectl get pods --watch
```

This one has a placeholder you need to replace first:

```bash norun
kubectl describe pod <pod-name>
```

Blocks that are not shell commands, such as this manifest, get **Copy** too:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: learn-demo
data:
  greeting: hello
```

## Next

Go on to [Checking your work](02-check.md), or back to the
[start page](README.md).
