# Legacy call-quality baseline

Recorded on 2026-12-12 with the pre-change Python path, in a fresh temporary
library containing only copies of synthetic inputs. Both recognizers completed
all four fixtures twice, with exactly the same scores on both repeats. Numbers
below are **per** repeat, not the two runs added together. This does not measure
quality on actual calls, capture on a device, or word timing in the exported
legacy text.

## Run and inputs

This is a historical measurement. The Python pipeline and its runner were
removed. Use the [current runner](candidate.md#reproduce) for new comparisons.
The local snapshot
`/private/tmp/sozvon-baseline-01-xaqfbvmo/frozen/engine` includes the original
working-tree changes and untracked GigaAM adapter. Its HEAD was
`39549b8b0b8b51d1440033ed4d6844b11b54bb75`; HEAD alone isn't this build.
[Manifest](legacy-manifest.json) records per-file source and input hashes, runtime,
package versions, model revisions and installed hashes. The separate approximate
[word bounds](../../Tests/Fixtures/speaker-turns/word-boundaries.json) were
reviewed from fixture PCM, not model output. SHA-256:
`fe4cfc162d1907b772ffdd59f827c329b94f8325d73f050bf031bbc18faa8330`.
The new [control inputs](../../Tests/Fixtures/call-quality/) are two ordinary
Piper calls (three synthetic voices each), plus unambiguous anchor speech and
one actual two-voice overlap on the system track. The 60 ms handoff, independent
150 ms microphone reply and 150 ms copy share the original fixture.

The baseline runner used installed local models without names, speaker counts or
summary, and captured input copies, CLI logs, transcript files and observer
traces. Original artifacts are at
`/private/tmp/sozvon-baseline-01-xaqfbvmo/repeated/<model>/<repeat>/<fixture>/`.
Full weight fingerprints live in the manifest rather than in this table.

## Result

Each row accounts for all reference words. A substitution also counts as a missing
reference word. Words not aligned to expected speech are reported as insertions,
never used to fill a gap in a different occurrence. Timing is used for segment
alignment, not guessed word positions. Labels are mapped once per call from
anchors; an unidentifiable extra group (or an ambiguous measurement) is
unscorable, whereas an explicit unassigned word is unresolved.

| Recognizer | Set | Correct / expected | Recognized / expected | Wrong | Unresolved | Missing | Unscorable | Substitutions | Insertions |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| GigaAM v4 MLX | ordinary-a | 17/22 | 21/22 | 0 | 0 | 1 | 4 | 1 | 0 |
| GigaAM v4 MLX | ordinary-b | 22/23 | 22/23 | 0 | 0 | 1 | 0 | 1 | 0 |
| GigaAM v4 MLX | overlap anchors | 21/22 | 21/22 | 0 | 0 | 1 | 0 | 1 | 0 |
| GigaAM v4 MLX | overlap | 0/6 | 4/6 | 0 | 0 | 2 | 4 | 0 | 0 |
| GigaAM v4 MLX | speaker-turns anchors | 20/21 | 20/21 | 0 | 0 | 1 | 0 | 1 | 0 |
| GigaAM v4 MLX | handoff | 3/3 | 3/3 | 0 | 0 | 0 | 0 | 0 | 0 |
| GigaAM v4 MLX | independent reply, both tracks | 2/4 | 2/4 | 0 | 0 | 2 | 0 | 1 | 0 |
| GigaAM v4 MLX | original remote speech in echo case | 2/2 | 2/2 | 0 | 0 | 0 | 0 | 0 | 0 |
| Whisper large-v3 | ordinary-a | 17/22 | 22/22 | 0 | 0 | 0 | 5 | 0 | 0 |
| Whisper large-v3 | ordinary-b | 22/23 | 22/23 | 0 | 0 | 1 | 0 | 1 | 0 |
| Whisper large-v3 | overlap anchors | 15/22 | 15/22 | 0 | 0 | 7 | 0 | 3 | 0 |
| Whisper large-v3 | overlap | 0/6 | 5/6 | 0 | 0 | 1 | 5 | 0 | 0 |
| Whisper large-v3 | speaker-turns anchors | 21/21 | 21/21 | 0 | 0 | 0 | 0 | 0 | 0 |
| Whisper large-v3 | handoff | 3/3 | 3/3 | 0 | 0 | 0 | 0 | 0 | 0 |
| Whisper large-v3 | independent reply, both tracks | 2/4 | 2/4 | 0 | 0 | 2 | 0 | 0 | 0 |
| Whisper large-v3 | original remote speech in echo case | 2/2 | 2/2 | 0 | 0 | 0 | 0 | 0 | 0 |

- Each model had one detected split of an anchor voice in ordinary-a, no detected
  anchor merge. Split-only labels have no defensible author mapping in this score.
- Both retained and attributed the short remote «Да» (1/1). Neither confirmed
  the microphone copy as local speech (0/1). Neither showed it as uncertain.
- At 17.76 s GigaAM recognized «Data.» on the microphone, which survived
  transcription and attribution. This is an ASR substitution, not a detected
  echo error. Whisper recognized «Да-да.»; the observed text-based echo filter
  removed **both** the independent reply and the real copy. That's 1/1
  independent replies wrongly removed by echo, not an ASR omission.
- Neither recognized both voices correctly during overlap. An unidentified group
  and missing text are different failures. Exported legacy word-time error is
  unavailable; raw trace times can be inspected without inferring final word times.

## Acceptance thresholds frozen before candidate runs

Same corpus, two repeats, tested independently per recognizer. Observed baseline
score variation is zero; require the gates in each repeat.

1. Per ordinary call and recognizer: correct is no lower than the table; wrong,
   unresolved, unscorable, missing and insertions (including out-of-interval
   output) are no higher. Report split/merge separately.
2. The quick reply is recognized and attributed to B (1/1). No confirmed
   microphone copy (0/1) and no proven suppression of independent speech (0/1).
   Whisper: both independent microphone words correct (2/2). No specific
   ASR substitution fix is prescribed for GigaAM.
3. Sum handoff, independent reply and overlap: each model has at least 6 correct
   reference words out of 13 (legacy 5/13), without increasing missing, wrong,
   or the sum of unresolved and unscorable. Report insertion and timing
   results separately. A synthetic pass is not a claim about real calls.
