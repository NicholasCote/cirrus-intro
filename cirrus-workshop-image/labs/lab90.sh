# Demo lab for learn mode (learn-demo/02-check.md). Sourced by cirrus-check,
# which provides check, check_eq and check_out. 90 keeps it clear of the real
# lab numbers.
#
# Local only, so it passes or fails on the lesson's own step and not on the
# state of the cluster; the cluster is covered by cirrus-check's session checks.

lab_checks() {
    local f="${CIRRUS_WORKDIR:-${HOME}/cirrus-intro}/learn-demo/hello.txt"
    check     "demo file exists (${f})"     test -f "$f"
    check_out "demo file says hello"        "hello from" cat "$f"
}
