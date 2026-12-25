# Resume call processing by stage

When recording ends, save the tracks, marks and a draft in the catalogue. Do not open the window, change the current selection or present the description form. Drafts stay out of the processing queue, including after restart.

Open the form only on “Describe”. Calendar suggestions are optional. Only “Transcribe” starts processing, including audio preparation, diarization, recognition and matching speakers against the [voice library](0002-recognize-voices-across-projects.md). The selected project informs the Whisper prompt, text replacements and subsequent summary.

Closing the form is equivalent to “Later”: keep the draft and its fields. “Don’t Transcribe” discards the fields and any intermediate results from earlier builds, keeping the original recording. Neither action changes the voice library.

Commit each completed stage's result and status together in SQLite so that after a restart the app resumes at the first unfinished stage rather than repeating the whole call. Keep timed words and speaker intervals independently: switching between Whisper and GigaAM reuses diarization, rerunning diarization reuses recognition, and either change requires a fresh word attribution. Retrying a summary uses the current structured transcript without rerunning either audio model.

Changing a transcribed call’s project moves it immediately without rerunning any stage. Preserve the transcript, diarization and manual corrections. If the recording is still available, offer retranscription with the new project’s context, reusing the existing diarization.

Corrections take effect immediately in the editor, search and local MCP. Changing the transcript text or reassigning words to another speaker changes the transcript revision. Renaming a voice identity or correcting a speaker’s link updates [participant names in the summary](0003-use-a-structured-transcript-throughout.md) immediately without changing the revision or making the summary stale.

After a revision or project change, mark the existing summary as stale and keep it visible until a replacement succeeds. Offer a manual refresh instead of invoking the assistant automatically. A summary is current only if both the transcript revision and the call’s project still match those used to generate it, even if either changed during generation.

In MCP results, list action items from stale summaries separately under “Требует проверки” rather than counting them as current [personal commitments](0003-use-a-structured-transcript-throughout.md). As soon as a current summary is available, automatically replace that call’s stale items with the new summary’s items, applying the usual ownership rules.
