# Checking your work

`cirrus-check` checks your session: the kubeconfig, the namespace, and that the
cluster answers. Given a lab number, it then checks that lab's work as well. A
**Check** button runs it and shows the result here instead of in the terminal.

## Try it before doing anything

This check should **fail**: the file it looks for does not exist yet.

:::check 90

## Do the work

Create the file the check looks for:

```bash
mkdir -p "$CIRRUS_WORKDIR/learn-demo"
echo "hello from $USER" > "$CIRRUS_WORKDIR/learn-demo/hello.txt"
cat "$CIRRUS_WORKDIR/learn-demo/hello.txt"
```

## Check again

Now it should **pass**:

:::check 90

If the session checks above the lab section fail, sign in first: run
`kubectl get pods` from [the previous lesson](01-run-and-copy.ipynb#signing-in-to-the-cluster)
and follow the prompt.

The link above points at a `.ipynb`, which is how the workshop's notebook
lessons link to each other. Learn mode sends it to the matching `.md` lesson. It
does not resolve when this file is read on GitHub, where only the `.md` exists.

## Start over

To run the first check again and see it fail, remove the file:

```bash
rm -f "$CIRRUS_WORKDIR/learn-demo/hello.txt"
```

Back to [the top of this page](#checking-your-work) or the
[start page](README.md).
