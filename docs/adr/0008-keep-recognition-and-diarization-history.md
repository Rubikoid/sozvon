# Keep recognition and diarization history

Keep every successful recognition and diarization result for a call, with manual corrections stored separately from model output. A user can restore an earlier result without rerunning the models, even after the original audio has expired. All versions reference the same recording rather than duplicating audio.

Keep the active transcript available during reprocessing. On success, carry over manual corrections [by recording time](0001-attribute-words-before-grouping-utterances.md) and activate the new version automatically, without requiring a comparison or confirmation. The call detail view lets the user compare versions and switch back; search, local MCP and summary generation follow the active version.

Keep each [summary citation](0003-use-a-structured-transcript-throughout.md) tied to the transcript version the assistant used. If that version is no longer active, open the cited passage read-only without switching the active version. Indicate that the user is viewing a different version and offer to jump to the same recording time in the active transcript. Use time for this jump because reprocessing can split or combine utterances.

If recognition or diarization fails during reprocessing, keep the previous version active and [reuse completed stages on retry](0007-resume-call-processing-by-stage.md). A failed summary does not block activation of the new transcript; mark any previous summary as stale. Unidentified speakers and disputed words also do not block activation, but [automatic audio removal](0006-store-the-call-library-in-sqlite.md) remains blocked in all three cases, even when the previous version was complete.

If the first transcription succeeds but diarization fails, make the partial transcript readable and searchable. Label independent microphone speech “Я” and system speech “Собеседники” without guessing individual identities; show the failure and offer “Повторить диаризацию” using the saved word timings. Do not generate a summary automatically from this partial transcript.
