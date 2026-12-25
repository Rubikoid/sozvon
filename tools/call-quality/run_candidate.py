"""Measure the Swift pipeline with actual local model workers, without launching AppKit."""
from collections import Counter
import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

from score import align, score, turn_tokens, words


HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
MODELS = ("gigaam-v4", "large-v3")
FIXTURES = [REPO / "Tests/Fixtures/speaker-turns", *sorted((REPO / "Tests/Fixtures/call-quality").iterdir())]


def digest(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def hashes(root):
    return {str(file.relative_to(root)): digest(file) for file in sorted(root.rglob("*"))
            if file.is_file() and "__pycache__" not in file.parts}


def invoke(binary, python, source, data, model, fixture, result):
    call = result / "call"
    shutil.copytree(fixture, call)
    library = result / "library"
    library.mkdir()
    env = {key: os.environ[key] for key in ("HOME", "PATH", "TMPDIR") if key in os.environ}
    env.update(SOZVON_LIBRARY_DIR=str(library), SOZVON_LIBRARY_HEADLESS="1", SOZVON_LIBRARY_PYTHON=str(python))
    options = ["-engineDir", str(data)]
    if source is not None:
        options += ["-scriptsDir", str(source / "bin")]
    with (result / "run.log").open("w") as log:
        subprocess.run([str(binary), "--library-smoke", "score", str(call), model, *options],
                       env=env, stdout=log, stderr=subprocess.STDOUT, check=True,
                       timeout=150)
    raw = json.loads((library / "candidate.json").read_text())
    rows = [{**word["speech"], "track": word["speech"]["source"],
             "speaker": word.get("speaker"), "text": word["text"],
             "suppressed": word.get("echo") == "confirmed"} for word in raw["words"]]
    dropped = [row for row in rows if row["suppressed"]]
    reference = json.loads((call / "reference.json").read_text())
    scored = score(reference, rows, dropped)
    annotated = call / "word-boundaries.json"
    manual = json.loads(annotated.read_text())["words_by_utterance"] if annotated.is_file() else {}
    turns = reference["expected_utterances"]
    aligned, _, _ = turn_tokens(rows, turns)
    bounds = []
    for i, turn in enumerate(turns):
        times = manual.get(str(i), turn.get("words", []))
        if len(times) != len(words(turn["text"])):
            continue
        for op, begin, end, left, right in align(turn, aligned[i]):
            if op != "equal":
                continue
            for expected, observed in zip(times[begin:end], aligned[i][left:right]):
                if len(words(observed["text"])) != 1:
                    continue  # one ASR timestamp for two lexical words is not a word-level result
                bounds.append({
                    "case": turn["case"], "track": turn["track"], "word": expected["text"],
                    "start_error": round(observed["start"] - expected["start"], 5),
                    "end_error": round(observed["end"] - expected["end"], 5),
                })
    scored["word_timing"] = {"measured": bounds, "expected": sum(
        len(manual.get(str(i), turn.get("words", []))) for i, turn in enumerate(turns))}
    return scored


def gates(scores):
    failures = []
    for fixture in ("ordinary-a", "ordinary-b"):
        before = {"ordinary-a": 17, "ordinary-b": 22}[fixture]
        measured = scores[fixture]["cases"]["ordinary"]
        missing = 0 if fixture == "ordinary-a" and scores["model"] == "large-v3" else 1
        unknown = (5 if scores["model"] == "large-v3" else 4) if fixture == "ordinary-a" else 0
        total_inserted = measured.get("insertions", 0) + scores[fixture]["cases"].get("outside_intervals", {}).get("insertions", 0)
        limits = dict(wrong=0, unresolved=0, missing=missing, unscorable=unknown)
        if measured.get("correct", 0) < before or any(measured.get(k, 0) > v for k, v in limits.items()) or total_inserted:
            failures.append(f"{fixture}: {measured}; out-of-interval included insertions={total_inserted}")
    readings = scores["speaker-turns"]["cases"]
    if readings["remote_handoff"]["short_replies_correct"] != 1:
        failures.append("short remote reply lost or misattributed")
    if readings["echo"]["echo_confirmed_copies"] or readings["real_reply"]["independently_spoken_removed_as_echo"]:
        failures.append("echo: false confirmation or false suppression")
    if scores["model"] == "large-v3":
        mic = next(row for row in scores["speaker-turns"]["details"] if row["track"] == "mic" and row["case"] == "real_reply")
        if mic["counts"].get("correct", 0) != 2:
            failures.append("Whisper: independent mic reply not 2/2")
    difficult = Counter()
    for case in (readings["remote_handoff"], readings["real_reply"], scores["overlap"]["cases"]["overlap"]):
        difficult.update(case)
    missing, unknown = (3, 5) if scores["model"] == "large-v3" else (4, 4)
    if difficult["correct"] < 6 or difficult["missing"] > missing or difficult["wrong"] > 0 or (
        difficult["unscorable"] + difficult["unresolved"] > unknown
    ):
        failures.append(f"difficult: {dict(difficult)}")
    return failures


def main(binary, installed, output, repeats):
    output.mkdir(parents=True)
    source = None
    if binary.suffix == ".app":
        bundle = output / binary.name
        shutil.copytree(binary, bundle, symlinks=True)
        frozen_binary = bundle / "Contents/MacOS/Sozvon"
        engine = bundle / "Contents/Resources/engine"
    else:
        frozen_binary = output / "Sozvon"
        shutil.copy2(binary, frozen_binary)
        source = output / "engine-source"
        shutil.copytree(REPO / "engine", source, ignore=shutil.ignore_patterns(".venv", "__pycache__", ".pytest_cache"))
        engine = source
    data = output / "engine-data"
    data.mkdir()
    for kind in ("models", "hf-cache"):
        (data / kind).symlink_to((installed / kind).resolve(strict=True), target_is_directory=True)
    python = Path(sys.executable).absolute()
    manifest = dict(binary_sha256=digest(frozen_binary), engine_sha256=hashes(engine),
                    fixture_sha256={fixture.name: hashes(fixture) for fixture in FIXTURES})
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    failed = []
    for model in MODELS:
        for repeat in range(1, repeats + 1):
            scores = {"model": model}
            for fixture in FIXTURES:
                result = output / model / str(repeat) / fixture.name
                try:
                    scores[fixture.name] = invoke(frozen_binary, python, source, data, model, fixture, result)
                except (OSError, ValueError, subprocess.SubprocessError) as error:
                    failed.append(f"{model}/{repeat}/{fixture.name}: {error}")
                    print(failed[-1], flush=True)
                    continue
                (result / "score.json").write_text(json.dumps(scores[fixture.name], ensure_ascii=False, indent=2) + "\n")
                print(model, repeat, fixture.name, json.dumps(scores[fixture.name]["cases"], ensure_ascii=False), flush=True)
            reasons = gates(scores) if len(scores) == len(FIXTURES) + 1 else ["Incomplete run"]
            print(f"{model}/{repeat}: {'FAIL ' + '; '.join(reasons) if reasons else 'PASS'}", flush=True)
            failed.extend(reasons)
    return bool(failed)


if __name__ == "__main__":
    binary, models, destination = map(lambda arg: Path(arg).resolve(), sys.argv[1:4])
    sys.exit(main(binary, models, destination, int(sys.argv[4])))
