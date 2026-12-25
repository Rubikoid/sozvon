"""Compare output labels/tokens with the reviewed, same-track speech intervals.

Each output token is consumed at most once. Each anchor mapping is per call.
"""
from collections import Counter, defaultdict
from difflib import SequenceMatcher
import re

import numpy as np
from scipy.optimize import linear_sum_assignment

PAD = 0.32  # recognition edges may lead the audible speech
CLASSES = ("correct", "wrong", "unresolved", "missing", "unscorable")


def words(text):
    return re.findall(r"[^\W_]+", text.casefold().replace("ё", "е"))


def overlap(left, right, pad=0):
    if left["start"] == left["end"] and right["start"] - pad <= left["start"] <= right["end"] + pad:
        return 1e-9
    return min(left["end"], right["end"] + pad) - max(left["start"], right["start"] - pad)


def turn_tokens(rows, turns):
    output = defaultdict(list)
    ambiguous = []
    insertions = []
    for row in sorted(rows, key=lambda r: (r["start"], r["end"])):
        if row.get("suppressed"):
            continue
        nearby = [i for i, ref in enumerate(turns) if ref["track"] == row["track"] and overlap(row, ref, PAD) > 0]
        for index, text in enumerate(words(row["text"])):
            token = {**row, "token": text, "row_token": index}
            possible = [i for i in nearby if text in words(turns[i]["text"])]
            if not possible:
                possible = nearby
            at_time = [i for i in possible if overlap(row, turns[i]) > 0]
            if at_time:
                possible = at_time
            if len(possible) == 1:
                output[possible[0]].append(token)
            elif not possible:
                insertions.append(token)
            else:
                ambiguous.append({**token, "candidate_turns": possible})
    return output, ambiguous, insertions


def align(ref, tokens):
    expected = words(ref["text"])
    actual = [t["token"] for t in tokens]
    return SequenceMatcher(a=expected, b=actual, autojunk=False).get_opcodes()


def anchor_mapping(turns, tokens):
    weights = Counter()
    for i, turn in enumerate(turns):
        if turn["case"] not in {"anchor", "ordinary"} or turn["track"] != "system":
            continue
        for op, _, _, begin, end in align(turn, tokens[i]):
            if op == "equal":
                weights.update((t["speaker"], turn["speaker"]) for t in tokens[i][begin:end] if t["speaker"])
    expected = sorted({ref["speaker"] for ref in turns if ref["track"] == "system"})
    labels = sorted({label for label, _ in weights})
    matrix = np.zeros((len(labels), len(expected) + len(labels)), dtype=int)
    for row, label in enumerate(labels):
        for col, voice in enumerate(expected):
            matrix[row, col] = weights[label, voice]
    chosen = linear_sum_assignment(matrix, maximize=True)
    best = matrix[chosen].sum()
    agreed = {}
    for row, col in zip(*chosen):
        if matrix[row, col] <= 0:
            continue
        without = matrix.copy()
        without[row, col] = 0
        if without[linear_sum_assignment(without, maximize=True)].sum() < best:
            agreed[labels[row]] = expected[col]
    split = sum(len({label for label, v in weights if v == voice}) > 1 for voice in expected)
    merged = sum(len({voice for v, voice in weights if v == label}) > 1 for label in labels)
    return {"Я": "me", "me": "me", **agreed}, split, merged


def score(reference, rows, dropped=None):
    turns = reference["expected_utterances"]
    tokens, ambiguous, insertions = turn_tokens(rows, turns)
    mapping, splits, merges = anchor_mapping(turns, tokens)
    dropped_mic = [{**row, "track": "mic", "suppressed": False}
                   for row in dropped or [] if row.get("track", "mic") == "mic"]
    removed, _, _ = turn_tokens(dropped_mic, turns)
    cases = defaultdict(Counter)
    details = []
    possible = defaultdict(set)
    for token in ambiguous:
        for i in token["candidate_turns"]:
            possible[i].add(token["token"])
    for i, ref in enumerate(turns):
        counts = Counter(expected=len(words(ref["text"])))
        missing_words = Counter()
        current = tokens[i]
        for op, start, end, first, last in align(ref, current):
            if op == "equal":
                for token in current[first:last]:
                    counts["recognized"] += 1
                    label = token["speaker"]
                    voice = mapping.get(label)
                    key = ("unresolved" if label is None else "unscorable" if voice is None
                           else "correct" if voice == ref["speaker"] else "wrong")
                    counts[key] += 1
                continue
            edits = min(end - start, last - first)
            counts["substitutions"] += edits
            counts["insertions"] += last - first - edits
            for text in words(ref["text"])[start:end]:
                key = "unscorable" if text in possible[i] else "missing"
                counts[key] += 1
                if key == "missing":
                    missing_words[text] += 1
                counts["ambiguous_reference_words"] += key == "unscorable"
        cases[ref["case"]].update(counts)
        details.append({**ref, "counts": dict(counts), "tokens": [t["token"] for t in current],
                        "attributed_labels": [t["speaker"] for t in current]})
        if ref["case"] == "real_reply" and ref["track"] == "mic":
            # Match removed words to the missing lexical occurrences, not to the
            # whole reply or a surviving repetition with the same spelling.
            removed_words = Counter(t["token"] for t in removed[i] if overlap(t, ref) > 0)
            proved = bool(missing_words & removed_words)
            cases["real_reply"].update(independent_replies=1, independently_spoken_removed_as_echo=int(proved),
                                       missing_reply_without_proven_echo=int(bool(missing_words) and not proved))

    for non_speech in reference.get("non_utterances", ()):
        inside = [t for t in insertions if t["track"] == non_speech["track"] and overlap(t, non_speech) > 0]
        confirmed = sum(mapping.get(t["speaker"]) == "me" for t in inside)
        cases["echo"].update(echo_copies=1, echo_confirmed_copies=int(confirmed > 0), echo_confirmed_words=confirmed,
                             echo_unresolved_words=sum(t["speaker"] is None for t in inside))
    for reply in details:
        if reply["case"] != "remote_handoff" or len(words(reply["text"])) != 1:
            continue
        c = reply["counts"]
        cases["remote_handoff"].update(short_replies=1, short_replies_survived=c.get("recognized", 0),
                                       short_replies_correct=c.get("correct", 0))
    if insertions:
        cases["outside_intervals"].update(insertions=len(insertions))
    return {
        "mapping": mapping, "anchor_label_splits": splits, "anchor_label_merges": merges,
        "cases": {case: {**dict.fromkeys(CLASSES, 0), **counts} for case, counts in cases.items()},
        "unmatched_insertions": insertions, "ambiguous_output_tokens": ambiguous, "details": details,
    }
