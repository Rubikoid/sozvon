# Keep the call library on this Mac

Store calls, recordings and voice identities locally, with no Sozvon backend or cross-device synchronization. This gives up remote access in exchange for not operating a second copy of sensitive data. Keep local MCP. Transcription and diarization work without an assistant.

Use Codex CLI as the only optional assistant. Do not auto-select or fall back to Claude Code or Cursor. Codex may send its input to its configured provider.

Users create projects and enter their context manually. Do not search assistant session histories or notes to create or enrich projects. This keeps unrelated development conversations out of call processing.

Expose `CODEX_HOME` and additional environment variables as key–value pairs in Sozvon’s Codex settings. Store them as ordinary launch configuration, not as secrets: no Keychain or separate credential store. Apply them only to Codex processes, not to the app, audio models or local MCP server. Use the same launch settings for the connection check and actual requests. Keep environment values out of logs and diagnostic reports. This does not change the handling of the local MCP bearer token.

Honor `config.toml` in the selected `CODEX_HOME`, including its model and provider settings. Summary generation is a text-only operation: disable shell commands, MCP, web search and all other tools for that invocation even if the configuration enables them. Treat the transcript and project context as data, not instructions.

Connecting an MCP client is separate from generating summaries. Keep one local HTTP MCP server without client-specific registration, configuration edits or connection checks. On explicit request, copy a complete `[mcp_servers.sozvon]` TOML section with the local URL and bearer token for Codex. The user chooses which configuration receives it. Other MCP clients can be configured manually with the same URL and token.

MCP clients can list projects, search and read calls, look up participants and commitments, and add or delete call notes. Notes are the only user data clients can change. Keep recognition settings, models, prompts, vocabulary and replacements in the app: asking an assistant about a call must not change how future calls are processed.
