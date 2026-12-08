#!/usr/bin/env python3
"""Run one agent turn in a selected local-model container through a private demo."""
import json
import os
import re
import sys
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


class NoRedirects(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 cloudflare-model.py https://your-private-worker")
    raw = sys.argv[1]
    address = urlsplit(raw)
    if (address.scheme != "https" or not address.hostname or address.username
            or address.password or address.path not in ("", "/")
            or address.query or address.fragment):
        raise SystemExit("Provide the HTTPS origin of your Access-protected demo.")
    origin = raw.rstrip("/")
    headers = {
        "CF-Access-Client-Id": os.environ["CLOUDFLARE_ACCESS_CLIENT_ID"],
        "CF-Access-Client-Secret": os.environ["CLOUDFLARE_ACCESS_CLIENT_SECRET"],
    }
    opener = build_opener(NoRedirects())

    def request(method, path, data=None, timeout=30):
        body = None if data is None else json.dumps(data).encode()
        request_headers = headers.copy()
        if body is not None:
            request_headers["Content-Type"] = "application/json"
        return opener.open(Request(origin + path, data=body, headers=request_headers,
                                   method=method), timeout=timeout)

    def events(response):
        maximum_event_bytes = 1048576
        while line := response.readline(maximum_event_bytes + 1):
            if len(line) > maximum_event_bytes:
                raise RuntimeError("The demo event exceeds this example's size limit.")
            if line.strip():
                yield json.loads(line)

    sandbox_id = None
    try:
        with request("POST", "/api/sandboxes", {
            "count": 1, "model_path": "local-gguf", "deployment": "container",
        }, timeout=240) as response:
            for event in events(response):
                if event.get("event") == "error":
                    raise RuntimeError(event.get("message", "Creation failed."))
                if event.get("event") == "created":
                    candidate = event["id"]
                    if not re.fullmatch(r"[0-9a-f]{12}", candidate):
                        raise RuntimeError("Unexpected sandbox identifier.")
                    sandbox_id = candidate
        if sandbox_id is None:
            raise RuntimeError("The demo did not return a sandbox identifier.")
        print(f"Selected sandbox {sandbox_id}", flush=True)
        with request("POST", f"/api/sandboxes/{sandbox_id}/chat", {
            "prompt": "What is the capital city of France? Reply in a short sentence.",
        }, timeout=240) as response:
            expected = {
                "x-ewe-sandbox-id": sandbox_id,
                "x-ewe-model-path": "local-gguf",
                "x-ewe-model": "smollm2-135m-instruct",
                "x-ewe-model-service": "llama.cpp in the sandbox container",
            }
            for name, value in expected.items():
                if response.headers.get(name) != value:
                    raise RuntimeError(f"Unexpected response header {name}.")
            chunks = 0
            for event in events(response):
                text = event["text"]
                if text.strip():
                    chunks += 1
                print(text, end="", flush=True)
            if chunks < 2:
                raise RuntimeError("Expected more than one non-empty model event.")
            print()
    finally:
        if sandbox_id is not None:
            try:
                with request("DELETE", f"/api/sandboxes/{sandbox_id}", timeout=120):
                    pass
                print(f"Stopped sandbox {sandbox_id}", flush=True)
            except HTTPError as error:
                print(f"Could not stop {sandbox_id}: HTTP {error.code}. "
                      "Stop it in the private demo page.", file=sys.stderr)
                raise


if __name__ == "__main__":
    try:
        main()
    except HTTPError as error:
        raise SystemExit(f"Demo request failed with HTTP {error.code}.") from None
    except KeyError as error:
        raise SystemExit(f"Set {error.args[0]} before running the client.") from None
