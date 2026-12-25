"""Exercise eight actual MCP HTTP calls against a disposable synthetic Swift library."""
import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[2]
EXPECTED = {"list_calls", "get_call", "search_calls", "list_profiles", "get_person", "get_commitments",
            "add_note", "delete_note"}


def main(binary, data, library, seed_binary=None):
    release = binary.suffix == ".app"
    bundled = binary / "Contents/Resources/engine/bin" if release else ROOT / "engine/bin"
    if release:
        if seed_binary is None:
            raise ValueError("Pass the debug executable as a fourth argument to seed synthetic summary/voice rows.")
        binary = binary / "Contents/MacOS/Sozvon"
    env = {**os.environ, "SOZVON_LIBRARY_DIR": str(library), "SOZVON_LIBRARY_HEADLESS": "1",
           "SOZVON_LIBRARY_PYTHON": sys.executable, "SOZVON_LIBRARY_EXECUTABLE": str(binary),
           "PYTHONDONTWRITEBYTECODE": "1"}
    options = ["-engineDir", str(data)]
    fixture = ROOT / "Tests/Fixtures/speaker-turns"
    if release:
        copied_fixture = library.parent / "call"
        shutil.copytree(fixture, copied_fixture)
        fixture = copied_fixture
        library.mkdir()
    else:
        options += ["-scriptsDir", str(bundled)]
    seed = subprocess.check_output([binary, "--library-smoke", "score" if release else "record", fixture, "large-v3", *options],
                                   env=env, text=True, timeout=160)
    result_prefix = "SMOKE SCORE " if release else "SMOKE OK "
    call = next(line.split()[2] for line in seed.splitlines() if line.startswith(result_prefix))
    setup = subprocess.check_output([seed_binary or binary, "--library-smoke", "mcp-setup", call],
                                    env=env, text=True, timeout=20)
    _, _, _, voice, project = setup.strip().split()
    token_path = library / ".mcp-token"
    with os.fdopen(os.open(token_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as file:
        file.write(secrets.token_hex(32))
    token = token_path.read_text()
    with socket.socket() as reserved:
        # The real Library.app may be open on 47817 while this smoke runs.
        reserved.bind(("127.0.0.1", 0))
        port = reserved.getsockname()[1]
        server_env = {**env, "SOZVON_MCP_TOKEN": token, "SOZVON_MCP_PORT": str(port)}
        if release:
            reserved.listen()
            blocked = subprocess.run([sys.executable, bundled / "library_mcp.py"], env=server_env, timeout=15)
            assert blocked.returncode == os.EX_CANTCREAT, blocked.returncode
    server = subprocess.Popen([sys.executable, bundled / "library_mcp.py"], env=server_env)
    url = f"http://127.0.0.1:{port}/mcp"
    headers = {"Accept": "application/json, text/event-stream", "Authorization": f"Bearer {token}"}

    def rpc(method, params=None, *, error=False):
        response = client.post(url, headers=headers,
                               json={"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})
        response.raise_for_status()
        if response.headers["content-type"].startswith("text/event-stream"):
            payload = json.loads(next(line[6:] for line in response.text.splitlines() if line.startswith("data: ")))
        else:
            payload = response.json()
        if not error:
            assert "error" not in payload, payload
        return payload

    def tool(tool_name, **arguments):
        result = rpc("tools/call", {"name": tool_name, "arguments": arguments})["result"]
        assert not result.get("isError"), (tool_name, result)
        return json.loads(result["content"][0]["text"])

    try:
        with httpx.Client(trust_env=False, timeout=15) as client:
            for _ in range(100):
                try:
                    unauth = client.post(url, json={})
                    break
                except httpx.ConnectError:
                    time.sleep(0.05)
            else:
                raise RuntimeError("MCP server did not bind the test port")
            assert unauth.status_code == 401
            other_token = client.post(url, headers={**headers, "Authorization": "Bearer " + secrets.token_hex(32)}, json={})
            assert other_token.status_code == 401
            rpc("initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                               "clientInfo": {"name": "synthetic-smoke", "version": "1"}})
            assert {tool["name"] for tool in rpc("tools/list")["result"]["tools"]} == EXPECTED
            assert tool("list_calls")[0]["id"] == call
            report = tool("get_call", call_id=call, part="both")
            assert report["summary"]["overview"] == "Synthetic test summary"
            assert report["notes"][0]["author"] == "local"
            assert report["transcript"][0]["attribution"] in {"speaker", "disputed", "possible_echo"}
            assert tool("list_profiles") == [{"id": project, "title": "Synthetic test project"}]
            assert tool("get_person", name=voice)["id"] == voice
            assert not tool("get_commitments", person=voice, project=project)["current"]
            tasks = tool("get_commitments", person=voice, project=project, include_done=True)["current"]
            assert tasks == report["summary"]["tasks"]
            assert tasks[0]["status"] == "done" and tasks[0]["voice_id"] == voice
            added = tool("add_note", call_id=call, text="MCP synthetic note")
            assert added["author"] == "mcp"
            note = added["id"]
            hit = tool("search_calls", text="MCP synthetic note")[0]
            assert hit["id"] == call and hit["match"] == {"part": "note", "note_id": note}
            direct = subprocess.check_output([binary, "--library-rpc", library, "get_call"],
                                             input=json.dumps({"call_id": call}), text=True, timeout=15)
            assert {(row["id"], row["author"]) for row in json.loads(direct)["notes"]} == {
                (report["notes"][0]["id"], "local"), (note, "mcp")
            }
            assert tool("delete_note", call_id=call, note_id=note)["deleted"]
            assert tool("get_call", call_id=call)["notes"] == report["notes"]
            rejected = rpc("tools/call", {"name": "transcribe_audio", "arguments": {}}, error=True)
            assert "error" in rejected or rejected["result"]["isError"]
            print("MCP OK: 8 calls, note authors/search target, resolved owner/status, unauthorized and removed-tool refusals")
            if release:
                print(f"Packaged Library MCP OK: loopback:{port}, occupied-port refusal and isolated token")
    finally:
        server.terminate()
        server.wait(timeout=5)


if __name__ == "__main__":
    main(*map(Path, sys.argv[1:]))
