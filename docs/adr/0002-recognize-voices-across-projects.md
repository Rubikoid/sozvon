# Determine speakers from audio and recognize their voices across projects

In the redesigned engine, estimate how many distinct speakers were heard from the recording, not from suggested names, the previous transcript, or the number of matches in the voice library. A speaker counts even when their identity is unknown.

Match those speakers against a user-wide voice library whose IDs are stable across calls and projects, rather than treating a name or a name–project pair as identity. Suggested names are not an exhaustive candidate list: a missing name must not rule out a match, and a listed name is not enough to assign one.

Identify remote speakers only by a confident voice match or an explicit user assignment. Never assign names by speaking order or because only one name was suggested: the list may include absent people and omit actual speakers. The assistant may summarize the labeled transcript but neither assigns nor suggests identities, so enabling summaries cannot change who said what.

The pre-transcription form collects the project, topic, recognition terms, language and summary preferences, not a participant list. Calendar invitees may be suggested when the user identifies a speaker manually. An invitation alone must not add anyone to the project’s people, the call’s participants or the summary.

If diarization splits a speaker into several groups, combine them within the call when each independently matches the same voice ID confidently and none speak simultaneously. Treat simultaneous speech as a conflict and keep uncertain matches separate for review. A shared display name alone never justifies a merge.

A previously unheard speaker with enough clean speech gets a voice identity automatically, without a name or manual enrollment. A confident match in a later call links to that ID even in another project. A brief interjection masked by another voice still belongs in the transcript, but is not sufficient on its own to establish a new identity.

An automatic match links the speaker to the existing identity for that call; it does not add the call's speech as a reference for future recognition. Adding a new sample to an existing identity requires manual confirmation. This forgoes automatic adaptation to a changed microphone so that one mistaken link does not influence later calls.

If several existing identities are plausible and none wins clearly, keep the speaker distinct within the call under a numbered label. Do not pick a candidate or create a new global identity to break the tie. The user can resolve the identity later; the transcript's speaker attribution must reflect that correction.

Correcting a mistaken match changes only the speaker’s link in that call. Renaming a person changes the display name in every call linked to that voice ID, leaving people with the same name but different IDs untouched. Neither action adds a reference sample; that requires a separate explicit choice.

Keep separate reference samples for each voice identity rather than averaging them into a single voice print, so that different recording conditions remain represented. Suggest possible duplicate identities automatically, but merge them only after the user confirms they are the same person. Preserve all samples and speaker links, including which identity each belonged to, so the user can undo a mistaken merge.

Build a reference sample from one speaker’s clean speech in a call, aiming for 10–20 seconds in total rather than requiring a single long turn. Prefer longer uninterrupted excerpts and exclude overlapping speech, echo and uncertain attributions. Shorter speech may suffice to recognize a known voice; if there is too little clean speech to create a new identity automatically, the user can still create one manually.

Save the original audio, the voice print, the model that produced it, the source call ID and the original time range of each excerpt. Keep the sample independently of the full recording so the user can listen when reviewing duplicates and recompute voice prints after a model change.
