# Security

## Reporting a vulnerability

Report vulnerabilities privately to the maintainer of the build you used.
Include the version or commit and steps to reproduce with synthetic data.
Do not post recordings, transcripts, logs or credentials in public issues.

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
