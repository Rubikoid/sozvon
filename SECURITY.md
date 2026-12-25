# Security

## Reporting a vulnerability

Please report it privately: open [a new security advisory](https://github.com/Able1991/sozvon/security/advisories/new) (the Security tab of the repository, Report a vulnerability). Do not open a public issue for it.

Say what you found, how to reproduce it and which version of Sozvon you used. You will get an answer within a few days. Once a fix is released, the advisory is published with credit to you, unless you prefer otherwise.

Only the latest release gets fixes.

## In scope

The macOS app, local inference workers, MCP server, and build and release
pipeline. Report vulnerabilities in macOS, Codex or other clients to their
respective vendors.

## Threat model

- Recording, transcription and voice matching run locally. See [What goes online](README.md#what-goes-online).
- Call text is untrusted. Optional summaries use Codex with tools disabled;
  the selected provider receives the summary input.
- The Mac account is trusted. Other processes running as that user can read
  the recordings, database, credentials and model environment.
- MCP listens on loopback and requires a bearer token. The app stores it in
  `.mcp-token` (mode 600). The copied TOML contains the token: keep it out of
  version control. Sozvon does not edit client configuration.
