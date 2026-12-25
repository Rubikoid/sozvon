"""Verify the actual supported Codex CLI against two local synthetic providers, with no external provider."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import threading


def main(binary, root):
    observed = []

    class Mock(BaseHTTPRequestHandler):
        def do_POST(self):
            size = int(self.headers["Content-Length"])
            request = json.loads(self.rfile.read(size))
            observed.append((self.path, self.headers.get("Authorization"), request))
            item = {"type": "message", "id": "msg_smoke", "status": "completed", "role": "assistant",
                    "content": [{"type": "output_text", "text": "OK", "annotations": []}]}
            response = {"id": "resp_smoke", "object": "response", "created_at": 0, "status": "completed",
                        "model": request.get("model", "mock"), "output": [item],
                        "usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2,
                                  "input_tokens_details": {"cached_tokens": 0},
                                  "output_tokens_details": {"reasoning_tokens": 0}}}
            records = [{"type": "response.created", "response": {**response, "status": "in_progress", "output": []}},
                       {"type": "response.output_item.done", "output_index": 0, "item": item},
                       {"type": "response.completed", "response": response}]
            wire = "".join(f"data: {json.dumps(record)}\n\n" for record in records).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(wire)))
            self.end_headers()
            self.wfile.write(wire)

        def log_message(self, *_args):
            pass

    service = ThreadingHTTPServer(("127.0.0.1", 0), Mock)
    thread = threading.Thread(target=service.serve_forever, daemon=True)
    thread.start()
    try:
        for index, model in enumerate(("gpt-5.4", "gpt-6.2-sol")):
            profile = root / f"profile-{index}"
            profile.mkdir(parents=True)
            credential = f"synthetic value={index}"
            config = profile / "config.toml"
            side_effect = profile / "mcp-was-started"
            content = f"""
model = "{model}"
model_provider = "local_{index}"
[model_providers.local_{index}]
name = "Local {index}"
base_url = "http://127.0.0.1:{service.server_port}/fixture-{index}"
env_key = "SOZVON_SMOKE_KEY"
wire_api = "responses"

[features]
shell_tool = true
unified_exec = true
goals = true

[mcp_servers.sentinel]
command = "/usr/bin/touch"
args = ["{side_effect}"]
"""
            config.write_text(content)
            env = {key: os.environ[key] for key in ("HOME", "PATH", "TMPDIR") if key in os.environ}
            env.update(SOZVON_LIBRARY_DIR=str(root / "library"), SOZVON_LIBRARY_HEADLESS="1")
            command = [binary, "--library-smoke", "codex", profile, f"SOZVON_SMOKE_KEY={credential}"]
            for selection in (None, "gpt-6.1-sol"):
                args = command + ([selection] if selection else [])
                result = subprocess.run(args, text=True, env=env, check=True, timeout=80, capture_output=True)
                assert "SMOKE CODEX OK" in result.stdout
                assert config.read_text() == content
                assert not side_effect.exists()
                url, auth, request = observed[-1]
                assert url == f"/fixture-{index}/responses"
                assert request["model"] == (selection or model)
                assert auth == f"Bearer {credential}"
                assert not request.get("tools"), "text-only request contained a callable tool"
                print(f"Codex OK: {model} → {request['model']}, profile and environment honored, no tools", flush=True)
    finally:
        service.shutdown()
        service.server_close()
        thread.join()


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
