"""Independent, track-relative ML outputs for the Swift-owned call pipeline."""
import os
from pathlib import Path

from . import asr_gigaam, audio, diarize, echo_evidence, langid, models, paths, prompt, voices, whisper


def timed_words(segments, source, key):
    result = []
    for segment in segments:
        if not whisper.keep_segment(segment):
            continue
        if not segment.get("words"):
            raise ValueError("ASR returned text without word timestamps")
        for word in segment["words"]:
            text = word[key].strip()
            if text:
                result.append(dict(source=source, start=word["start"], end=word["end"], text=text))
    return result


def whisper_words(tracks, context, data, model):
    local = models.local_whisper(data, model)
    if local is None:
        raise RuntimeError(f"ASR model is not installed: {model}")
    allowed = langid.parse_languages(context["call"]["language"])
    detector = langid.Detector(local)
    result = []
    for track in tracks:
        wav = Path(track["path"])
        language = allowed[0] if allowed and len(allowed) == 1 else langid.detect_track(
            langid.load_audio(wav), allowed, detector.probs)[0]
        initial, fallback = prompt.whisper_context(context, language)
        segments, _ = whisper.whisper_with_fallback(wav, local, language, initial, fallback, word_timestamps=True,
                                                   hallucination_silence_threshold=2.0)
        result.extend(timed_words(segments, track["source"], "word"))
    return result


def gigaam_words(tracks, data, model):
    if not models.is_downloaded(data, model):
        raise RuntimeError(f"ASR model is not installed: {model}")
    result = []
    with asr_gigaam.raw_recognizer(data, model) as recognize:
        for track in tracks:
            result.extend(timed_words(recognize(track["path"]), track["source"], "text"))
    return result


def inference(request):
    kind = request["step"]
    tracks = request["tracks"]
    if kind in {"voices", "sample"}:
        sources = {track["source"]: track for track in tracks}
        prints = {}
        ref = paths.engine_dir().wespeaker_cache / "refs/main"
        revision = ref.read_text().strip() if ref.is_file() else "unknown"
        model = f"{voices.MODEL}@{revision}"
        if kind == "sample":
            samples = [audio.decode(path) for path in request["clips"]]
            seconds = sum(len(chunk) / audio.SR for chunk in samples)
            vector = voices.embed(samples)
            if vector is not None:
                prints["sample"] = dict(model=model, values=vector.tolist(), seconds=seconds)
        for label, spans in request.get("voiceSpans", {}).items():
            chunks = []
            for span in spans:
                track = sources[span["source"]]
                start = span["start"] - track["offset"]
                chunks.append(audio.decode_span(track["path"], start, span["end"] - span["start"]))
            seconds = sum(len(chunk) / audio.SR for chunk in chunks)
            if seconds >= voices.MIN_MATCH_SPEECH and (vector := voices.embed(chunks)) is not None:
                prints[label] = dict(model=model, values=vector.tolist(), seconds=seconds)
        return model, revision, dict(words=[], intervals=[], fingerprints=prints)
    if kind == "echo":
        return "acoustic-coherence", "1", dict(words=[], intervals=[],
                                              echoEvidence=echo_evidence.compare(tracks, request["echoWindows"]))
    if kind == "diarize":
        system = next((track for track in tracks if track["source"] == "system"), None)
        if system is None:
            return "no-system-track", "none", dict(words=[], intervals=[])
        pipeline = paths.engine_dir().pyannote_cache
        revision = sorted(path.name for path in (pipeline / "snapshots").glob("*") if path.is_dir())
        turns = diarize.run(system["path"])
        diarize.unload()
        intervals = [dict(source="system", start=start, end=end, label=label) for start, end, label in turns]
        result = dict(words=[], intervals=intervals)
        try:
            result["embeddings"] = {
                label: vector.tolist() for label, vector in voices.cluster_vectors(system["path"], turns).items()
                if vector is not None
            }
            result["replyEmbeddings"] = {
                label: [vector.tolist() for vector in voices.fragment_vectors(system["path"], turns, label)]
                for label in dict.fromkeys(label for _, _, label in turns) if label not in result["embeddings"]
            } if len(result["embeddings"]) >= 2 else {}
        except voices.VoiceUnavailable as error:
            result["acousticWarning"] = str(error)
        return diarize.PIPELINE, ",".join(revision) or "unknown", result
    if kind != "words":
        raise ValueError(f"Unknown ML stage: {kind}")
    context = request["context"]
    model = context["call"]["model"]
    data = Path(os.environ["SOZVON_LIBRARY_MODEL_DATA"]) if "SOZVON_LIBRARY_MODEL_DATA" in os.environ else paths.data_dir()
    if model == "gigaam-v4":
        words = gigaam_words(tracks, data, model)
    elif model == "large-v3":
        words = whisper_words(tracks, context, data, model)
    else:
        raise ValueError(f"Unsupported library ASR model: {model}")
    return model, models.MODELS[model]["revision"], dict(words=words, intervals=[])
