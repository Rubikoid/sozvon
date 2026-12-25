# Store the call library in SQLite

Use one local SQLite database as the source of truth for calls, structured transcripts, manual corrections and voice identities across projects. Keep audio tracks as separate files referenced by the database; JSON and Markdown are optional exports, not inputs to the editor, search or local MCP. This gives up self-contained call folders so that a correction and its links to shared voices can be saved in one transaction.

Keep the database, models and settings in `~/Library/Application Support/Sozvon/`. Store recordings there by default, but allow the user to move the audio folder independently. Changing that folder does not switch libraries: transcripts, search and voice identities remain available when the audio volume is disconnected.

Always record to the Mac’s internal disk so that disconnecting the chosen audio volume cannot interrupt capture. Once recording stops, move the finished tracks to the chosen folder if it differs from the recording location. If the destination is unavailable or the transfer fails, keep the local tracks usable for transcription and playback and retry later; remove the local copy only after verifying the transfer.

Keep audio indefinitely by default. Users can opt into automatic removal after 7, 15, 30 or 60 days, but only when every requested processing step has succeeded and no speaker identity or word attribution remains unresolved. A failed summary blocks removal even if it can be retried from text alone; a summary the user opted out of does not.

Count the retention period from the moment the call meets all of these conditions, not from the recording date. Resolving the last disputed word in a month-old call today gives the user the full retention period starting today to review the result.

For each remote speaker, check the link to a [voice identity](0002-recognize-voices-across-projects.md), not the displayed label. An unnamed identity with a stable ID is sufficient. A speaker without a link blocks automatic removal, whether there was too little clean speech or several plausible matches.

Removing a call’s audio preserves transcripts, summaries, notes and manual corrections, but prevents playback of the full call, retranscription and rerunning diarization. [Reference samples](0002-recognize-voices-across-projects.md), including their audio clips and voice prints, remain in the voice library until explicitly deleted there.
