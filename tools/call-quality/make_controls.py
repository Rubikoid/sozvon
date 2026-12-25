"""Generate public synthetic Russian controls; the checked-in audio is the versioned test input.

Run with Piper 1.9.0 and the Denis, Irina and Dmitri medium Russian models named
denis.onnx, irina.onnx and dmitri.onnx (with their .onnx.json files).
"""
import json
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

import numpy as np
from piper_tts import PiperVoice

RATE = 22050
VOICE = {"remote_a": "denis", "remote_b": "irina", "me": "dmitri"}
FIXTURES = {
    "ordinary-a": (
        (0.5, "me", "Сегодня обсудим план работы на неделю."),
        (4.0, "remote_a", "Я собрал замечания и обновил список."),
        (8.0, "remote_b", "Хорошо, добавлю туда результаты проверки."),
        (12.0, "remote_a", "После обеда проверю готовый документ."),
    ),
    "ordinary-b": (
        (0.5, "remote_b", "Доброе утро, предлагаю начать со сроков."),
        (4.0, "me", "Встречу перенесли на следующий четверг."),
        (8.0, "remote_a", "Тогда у нас ещё три рабочих дня."),
        (12.0, "remote_b", "Завтра напишу короткое письмо коллегам."),
    ),
    "overlap": (
        (0.5, "remote_a", "Перед встречей я проверил записи в журнале."),
        (4.0, "remote_b", "Вчера мы открыли доступ к этим данным."),
        (8.0, "me", "Что ещё нужно проверить?"),
        (12.0, "remote_a", "Давайте начнём проверку после обеда."),
        (13.0, "remote_b", "Подождите!"),
        (17.0, "me", "Спасибо, я всё записал."),
    ),
}


def write_json(file, value):
    file.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def generate(name, script, destination, models):
    destination.mkdir(parents=True, exist_ok=False)
    duration = 22
    tracks = {key: np.zeros(duration * RATE) for key in ("mic", "system")}
    turns = []
    for start, speaker, text in script:
        chunks = list(models[speaker].synthesize(text))
        assert all(chunk.sample_rate == RATE for chunk in chunks)
        pcm = np.concatenate([chunk.audio_float_array for chunk in chunks])
        audible = np.flatnonzero(abs(pcm) > 0.003)
        pcm = pcm[audible[0]:audible[-1] + 1]
        track = "mic" if speaker == "me" else "system"
        offset = round(start * RATE)
        tracks[track][offset:offset + len(pcm)] += pcm * (0.4 / abs(pcm).max())
        end = round((offset + len(pcm)) / RATE, 5)
        case = "ordinary" if name.startswith("ordinary") else "overlap" if 12 <= start <= 13 else "anchor"
        turn = dict(case=case, track=track, speaker=speaker, start=start, end=end, text=text)
        if text == "Подождите!":
            # This is one physically placed word, not interpolation inside a phrase.
            turn["words"] = [dict(start=start, end=end, text=text)]
        turns.append(turn)
    if name == "overlap":
        first, second = [turn for turn in turns if turn["case"] == "overlap"]
        assert first["end"] > second["start"]
    for track, pcm in tracks.items():
        with tempfile.TemporaryDirectory() as scratch:
            wav = Path(scratch) / "track.wav"
            with wave.open(str(wav), "wb") as stream:
                stream.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
                stream.writeframes(np.rint(pcm * 32767).astype("<i2").tobytes())
            subprocess.run(["ffmpeg", "-v", "error", "-i", str(wav), "-c:a", "aac", "-b:a", "80k",
                            str(destination / f"{track}.m4a")], check=True)
    write_json(destination / "call.json", {
        "schema": 1, "id": "2026-12-12 12-00", "created_at": "2026-12-12T09:00:00Z",
        "status": "recorded", "languages": "ru", "summary": False, "names": [],
        "audio": {"mic_start": 0, "system_start": 0, "mic_seconds": duration, "system_seconds": duration},
    })
    write_json(destination / "reference.json", {
        "description": "Synthetic Russian call. Only words explicitly marked in words have measured boundaries.",
        "source": {"synthesizer": "Piper 1.9.0", "models": {k: f"ru_RU-{v}-medium" for k, v in VOICE.items()}},
        "expected_utterances": turns, "non_utterances": [],
    })


if __name__ == "__main__":
    voice_dir, output = map(Path, sys.argv[1:])
    voices = {key: PiperVoice.load(voice_dir / f"{name}.onnx") for key, name in VOICE.items()}
    for fixture, script in FIXTURES.items():
        generate(fixture, script, output / fixture, voices)
