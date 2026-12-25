# Call attribution: both models pass the synthetic gate

Both GigaAM v4 MLX and Whisper large-v3 passed the
[frozen thresholds](legacy-baseline.md#acceptance-thresholds-frozen-before-candidate-runs)
on four fixtures with two repeats each. Correct words in difficult cases rose
from **5/13 to 9/13** for GigaAM and **5/13 to 10/13** for Whisper. These are
synthetic calls; opening the app and recording both tracks on a Mac is a
separate acceptance check. The ordinary app remains the default.

The optimized, signed SQLite build reproduced all 16 reports using
its embedded engine. The frozen and current bundle's Mach-O and worker
hashes matched. Evidence:
`/private/tmp/sozvon-native-library.9mOyMh/native-quality` and its adjacent
`native-quality.log`. The Mach-O SHA-256 is
`17e6554969bc4f74fd03ef28c66aef19e68956c850807de3309a4b611ca39187`.

| Metric | GigaAM old → new | Whisper old → new |
|---|---:|---:|
| Ordinary-a correct | 17/22 → 21/22 | 17/22 → 22/22 |
| Ordinary-b correct | 22/23 → 22/23 | 22/23 → 22/23 |
| Short handoff reply with correct speaker | 1/1 → 1/1 | 1/1 → 1/1 |
| Independent mic reply words correct | 0/2 → 0/2 | 0/2 → 2/2 |
| Proven false echo suppression of real reply | 0/1 → 0/1 | 1/1 → 0/1 |
| Echo copies wrongly confirmed as local speech | 0/1 → 0/1 | 0/1 → 0/1 |
| Overlap correct | 0/6 → 4/6 | 0/6 → 3/6 |
| Difficult correct (required ≥6/13) | **5/13 → 9/13** | **5/13 → 10/13** |
| Difficult missing | 4 → 4 | 3 → 1 |
| Difficult unresolved / unscorable | 0 / 4 → 0 / 0 | 0 / 5 → 2 / 0 |

The masked short reply was not recovered. GigaAM still recognizes the
independent mic reply as «Data.»; this is an ASR substitution, not echo
suppression. The overlapping middle remains disputed when the evidence is
not enough to assign it. The gain comes from recognizing the same speaker
on the edges: independently embedded clean pieces of a split cluster must
agree on a clean anchor. In this fixture their cosines were 0.735 and 0.612
to the winning anchor, versus 0.189 and 0.122 to the other. The 17 ms
coactivity with the winner fits one diarizer frame; longer coactivity,
one available piece, or conflicting pieces do not permit joining clusters.

## Reproduce

```sh
SIGN_ID=- ./build.sh
scratch="$(mktemp -d /private/tmp/sozvon-scored-candidate.XXXXXX)"
engine/.venv/bin/python tools/call-quality/run_candidate.py \
  build/Sozvon.app \
  "$HOME/Library/Application Support/Sozvon" \
  "$scratch/quality" 2
```

Use `./build.sh` instead if the developer certificate is configured.

The runner freezes the entire bundle, hashes the optimized Mach-O, bundled
engine and fixtures, and uses the embedded workers. Its temporary engine-data
folder contains only symlinks to installed weights and model caches. Scoring
opens neither the app UI nor the usual SQLite library. Each release run accepts
only copies of hashed synthetic fixtures in an explicitly specified empty
temporary library. A failed gate returns nonzero without hiding outcomes.

## Earlier failed attempts

An early candidate lost the brief remote handoff by removing acoustic evidence
from anonymous short replies. Requiring independent replies to agree on the
same anchor restored it in both models. The first full candidate still failed
the gate: **5/13** for GigaAM and **7/13** for Whisper, with **0/6** correctly
attributed overlap words in each. Frozen evidence:
`/private/tmp/sozvon-baseline-01-xaqfbvmo/candidate-final` and its adjacent log.

On that first candidate, 3 GigaAM and 9 Whisper words could be paired with a
single delivered timestamp among 10 independently annotated word boundaries.
On those subsets mean absolute start/end errors were 216/73 ms and 441/286 ms,
respectively. Shared multi-word timestamps, missing and suppressed words were
not counted as paired. The corpus is too small for a timing-quality claim.

The acoustic-edge change first passed in `candidate-edges`; the integrated
headless debug run `candidate-release`, in the same evidence directory,
reproduced those counts. The scorer now tracks removed lexical occurrences
across multiple rows of a reply, with same-track timing and no credit for
a surviving duplicate. Rescoring all 16 archived legacy traces left their
entire score reports unchanged.
