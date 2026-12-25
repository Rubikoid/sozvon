"""The existing authenticated loopback MCP transport over Swift library operations."""
import errno
import json
import os
import socket
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from mcp.server.fastmcp import FastMCP

from sozvon_engine.mcp import http


def build_server(executable: str, library: str) -> FastMCP:
    server = FastMCP("sozvon")

    def call(tool, parameters):
        result = subprocess.run([executable, "--library-rpc", library, tool],
                                input=json.dumps(parameters, ensure_ascii=False), encoding="utf-8",
                                capture_output=True, timeout=20, check=False)
        if result.returncode != 0:
            raise RuntimeError(result.stderr.strip() or "The library operation failed")
        return result.stdout.rstrip()

    @server.tool()
    def list_calls(query: str = "", limit: int = 20) -> str:
        """List calls, newest first. Return IDs to use with get_call and notes."""
        return call("list_calls", {"query": query, "limit": limit})

    @server.tool()
    def get_call(call_id: str, part: str = "summary") -> str:
        """Return a call's summary, transcript or both, plus notes. Use its UUID."""
        return call("get_call", {"call_id": call_id, "part": part})

    @server.tool()
    def search_calls(text: str, limit: int = 20, also: list[str] | None = None) -> str:
        """Search active transcripts, notes, call topics, participants and summaries."""
        return call("search_calls", {"text": text, "limit": limit, "also": also})

    @server.tool()
    def list_profiles() -> str:
        """List only project IDs and titles."""
        return call("list_profiles", {})

    @server.tool()
    def get_person(name: str) -> str:
        """Read a voice profile by UUID or exact unambiguous name. Namesakes stay separate."""
        return call("get_person", {"name": name})

    @server.tool()
    def get_commitments(person: str = "", project: str = "", include_done: bool = False, limit: int = 50) -> str:
        """List current and stale commitments separately. Use voice and project IDs for exact filtering."""
        return call("get_commitments", {"person": person, "project": project, "include_done": include_done, "limit": limit})

    @server.tool()
    def add_note(call_id: str, text: str) -> str:
        """Add a plain-text note to one call; it appears in the app and search."""
        return call("add_note", {"call_id": call_id, "text": text})

    @server.tool()
    def delete_note(call_id: str, note_id: str) -> str:
        """Delete a note by its call and note IDs."""
        return call("delete_note", {"call_id": call_id, "note_id": note_id})

    return server


def run():
    import uvicorn

    server = build_server(os.environ["SOZVON_LIBRARY_EXECUTABLE"], os.environ["SOZVON_LIBRARY_DIR"])
    app = http.create_app(server, os.environ["SOZVON_MCP_TOKEN"])
    port = http.port()
    with socket.socket() as bound:
        bound.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            bound.bind((http.HOST, port))
        except OSError as error:
            if error.errno == errno.EADDRINUSE:
                return os.EX_CANTCREAT
            raise
        bound.listen()
        http.watch_parent()
        print("SOZVON_LIBRARY_MCP_BOUND", flush=True)
        config = uvicorn.Config(app, host=http.HOST, port=port, log_level="warning")
        uvicorn.Server(config).run(sockets=[bound])
    return 0


if __name__ == "__main__":
    sys.exit(run())
