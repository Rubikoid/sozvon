# Sozvon

A call transcript records what was said and who said it, even when the people speaking are not known by name.

## Language

**Project**: An optional grouping of calls that supplies vocabulary and context for transcription and summaries. A call’s current project can differ from the one used to produce its active transcript.

**Track**: Audio recorded from one source, such as the microphone or system output. A track can contain several voices, and a voice can be audible on more than one track.

**Speaker**: A distinct voice in a particular call. A speaker can be distinguished from the other speakers without knowing their name.
_Avoid_: speaker name as a synonym for speaker

**Speaker name**: The display name of a voice identity. Changing it updates the name in every linked call, not which words belong to each speaker.

**Word attribution**: The association between a spoken word and the speaker who said it in that call. Correcting an attribution changes whose words they are, not the speaker's identity.

**Disputed passage**: A stretch of a call where it is unclear who spoke or whether the microphone captured an independent reply or an echo. A missing speaker name alone does not make a passage disputed.

**Comparison excerpt**: A clear example of one candidate speaker’s voice from the same call, used to judge a disputed passage by ear. Unlike a reference sample, it requires no voice identity.

**Overlapping speech**: Two or more speakers talking at the same time, even if they share one track. A rapid handoff without simultaneous speech is not an overlap.

**Voice identity**: A persistent identity by which the same voice can be recognized across calls and projects in the user's library. It can be unnamed; two people with the same display name still have distinct identities.

**Reference sample**: One or more clean excerpts of the same speaker’s speech saved together for recognition in later calls. One voice identity can have several samples, for example from a headset and a phone.

**Voice print**: A numeric representation of a voice computed by a particular model. A print from a speaker in one call can be compared with prints from reference samples without making that speaker’s speech a reference for other calls.

**Speaker link**: The association between a speaker in one call and a voice identity in the library. A link can be automatic or confirmed by the user. A speaker can have no link, and correcting one link does not affect other calls.

**Suggested name**: A possible name for a speaker, such as a calendar invitee’s name, offered during manual identification. It is neither a speaker link nor evidence that the person attended or spoke.

**Transcript version**: A saved interpretation of one recording, combining recognized words with speaker assignments. Different versions of the same call can disagree about what was said or who said it.

**Transcript revision**: The text and word attributions of a transcript version at a particular point in its editing history. Renaming a speaker or changing their voice identity link does not change the revision.

**Active version**: The transcript version currently used for reading, search, assistant access and summaries. It need not be the newest version.

**Partial transcript**: Recognized speech available to read and search when speaker separation failed. This differs from a transcript where the speakers were successfully distinguished but some of their names are unknown.

**Utterance**: A passage of speech presented as one turn in a transcript. Its boundaries can differ between transcript versions.

**Stale summary**: A summary based on a different transcript revision or project than the call currently uses. Its action items need review before they can count as current commitments.

**Summary citation**: A link from a decision or action item to a supporting utterance in the transcript version used to generate the summary. Several utterances can support one item, for example when a task and its deadline were agreed on separately.

**Action item**: A task agreed on during a call. It can have a known deadline even when it is unclear who took it on.

**Mentioned owner**: Someone named as responsible for an action item without taking part in the call. The name alone does not identify a person in the voice library.

**Personal commitment**: An action item attributable to a particular person, even if their name is unknown. An action item with an unresolved owner is not a personal commitment of any candidate.
