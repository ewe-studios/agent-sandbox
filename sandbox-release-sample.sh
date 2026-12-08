#!/usr/bin/env bash
# Run the verified sample published with the selected Agent Sandbox release.
set -euo pipefail

curl -fsSL --proto '=https' --proto-redir '=https' \
    https://ewe-studios.github.io/agent-sandbox/install-release.sh |
    bash -s -- --run-firecracker-sample "$@"
