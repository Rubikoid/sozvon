# Keep call processing in Swift and use Python for ML inference

Sozvon is a personal macOS utility. Swift owns capture, job orchestration, interpretation of model outputs, and persistent state, including the structured transcript, manual corrections and voice identities. Python runs the models and returns inference results such as timed words, speaker intervals and voice embeddings; it does not own the call or write the authoritative transcript.

This retains the existing Python ML stack without adding a Rust core for platforms we do not target. The boundary lets Swift reassign words or correct a speaker without running the models again.

MCP reads transcripts from the call library. It does not run a separate transcription or diarization pipeline for arbitrary files: that would bypass word attribution, voice identities and corrections. Imported recordings must go through the same pipeline as recorded calls.
