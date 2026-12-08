#!/usr/bin/env bash
# Run a trusted Linux slave on a private Unix socket and call it from its host.
set -euo pipefail
umask 077
run=$(mktemp -d /tmp/ewe-slave-guide.XXXXXX)
slave_pid=
cleanup() {
    if [[ -n "$slave_pid" ]]; then
        kill "$slave_pid" 2>/dev/null || true
        wait "$slave_pid" 2>/dev/null || true
    fi
    rm -rf -- "$run"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$run/work"
agent_sandbox slave --listen "unix:$run/slave.sock" --plain-root / > "$run/slave.log" 2>&1 &
slave_pid=$!

python3 - "$run" <<'PY'
import base64
import json
from pathlib import Path
import struct
import subprocess
import sys
import time
import secrets

root = Path(sys.argv[1])
endpoint = "http://localhost/ewe.sandbox.slave.v1.SlaveService/"
curl = ["curl", "--fail", "--silent", "--show-error", "--max-time", "15",
        "--unix-socket", str(root / "slave.sock"),
        "-H", "Connect-Protocol-Version: 1"]

def request(method, message):
    body = json.dumps(message).encode()
    return json.loads(subprocess.check_output(
        [*curl, "-H", "Content-Type: application/json", "--data-binary", "@-", endpoint + method],
        input=body,
    ))

deadline = time.monotonic() + 10
while not (root / "slave.sock").is_socket():
    if time.monotonic() >= deadline:
        raise SystemExit("The slave did not create its socket.")
    time.sleep(0.1)
info = request("Info", {})
assert not info["prepared"] and not info["is_pid1"]
print(f'Slave responds on a private socket ({info["arch"]}).', flush=True)
request("Prepare", {
    "root": {"source": "Plain", "mode": "overlay"},
    "workdir": str(root / "work"), "env": [], "mounts": [], "dns": [],
    "limits": {
        "chunk_bytes": 65536, "max_exec_sessions": 1, "output_drain_timeout_ms": 2000,
        "upload_idle_timeout_ms": 60000, "input_queue_bytes": 262144,
        "max_message_bytes": 4194304, "event_queue_len": 4,
        "max_unpack_entries": 1024, "max_unpack_bytes": 16777216,
        "max_unpack_path_bytes": 4096,
    },
})
assert request("Info", {})["prepared"]
body = json.dumps({
    "exec_id": secrets.token_hex(8),
    "argv": ["/bin/echo", "Hello from the host slave."],
    "env": [], "cwd": None, "stdin": False, "timeout_ms": 5000,
}).encode()
with (root / "exec-request").open("wb") as stream:
    stream.write(struct.pack(">BI", 0, len(body)))
    stream.write(body)

output = bytearray()
exit_code = None
with subprocess.Popen(
    [*curl, "--no-buffer", "-H", "Content-Type: application/connect+json",
     "--data-binary", "@" + str(root / "exec-request"), endpoint + "Exec"],
    stdout=subprocess.PIPE,
) as process:
    while header := process.stdout.read(5):
        flags, length = struct.unpack(">BI", header)
        if length > 4194304:
            raise ValueError("The response frame exceeds the example limit.")
        message = json.loads(process.stdout.read(length))
        if flags == 2:
            if message.get("error"):
                raise RuntimeError(message["error"])
            continue
        if flags:
            raise ValueError("Unexpected Connect frame flags.")
        event = message["event"]
        if "Stdout" in event:
            output.extend(base64.b64decode(event["Stdout"]["data"], validate=True))
        elif "Exit" in event:
            exit_code = event["Exit"]["code"]
    assert process.wait() == 0
assert exit_code == 0 and output == b"Hello from the host slave.\n"
print(output.decode(), end="")
PY
