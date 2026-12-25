# Recognize speakers in earlier calls

Keep a voice print and its model identifier for each call’s speaker whenever there is enough clean speech, independently of the [reference library](0002-recognize-voices-across-projects.md), so past calls can be matched without reprocessing audio. Naming an identity immediately updates all calls linked to its ID; naming an identity or adding a reference sample also triggers a background check of earlier calls.

For unlinked speakers, apply confident matches automatically and offer ambiguous matches for review. If a different identity now matches better than an existing automatic link, suggest the change but keep the current link until the user confirms. Skip manually assigned or confirmed links entirely.
