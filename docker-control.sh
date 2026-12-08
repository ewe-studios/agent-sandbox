#!/usr/bin/env bash
# Start a private host control plane and one managed Docker sandbox.
set -euo pipefail
umask 077
run=$(mktemp -d "${TMPDIR:-/tmp}/ewe-docker-guide.XXXXXX")
address="unix:$run/control.sock"
control_pid=
sandbox_id=
cleanup() {
    local status=$?
    trap - EXIT
    if [[ -n "$sandbox_id" ]]; then
        agent_sandbox stop --connect "$address" "$sandbox_id" || status=1
    fi
    if [[ -n "$control_pid" ]]; then
        kill "$control_pid" 2>/dev/null || true
        wait "$control_pid" 2>/dev/null || true
    fi
    if ((status)); then cat "$run/control.log" >&2 || true; fi
    rm -rf -- "$run"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

docker info >/dev/null
docker pull alpine:3.22 >/dev/null
EWE_SANDBOX_STATE_DIR="$run/state" agent_sandbox serve \
    --listen "$address" --driver-order docker > "$run/control.log" 2>&1 &
control_pid=$!
for attempt in {1..100}; do
    [[ ! -S "$run/control.sock" ]] || break
    kill -0 "$control_pid"
    sleep 0.1
done
[[ -S "$run/control.sock" ]]
sandbox_id=$(agent_sandbox create --connect "$address" --driver docker --image alpine:3.22)
[[ -n "$sandbox_id" ]]
output=$(agent_sandbox exec --connect "$address" "$sandbox_id" -- /bin/echo 'Hello from a Docker slave.' </dev/null)
[[ "$output" = 'Hello from a Docker slave.' ]]
printf '%s\n' "$output"
agent_sandbox stop --connect "$address" --require-clean "$sandbox_id"
sandbox_id=
agent_sandbox list --connect "$address"
