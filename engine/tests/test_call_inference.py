import pytest

from sozvon_engine.call_inference import timed_words
from sozvon_engine.prompt import whisper_context


def test_distinct_track_words_and_required_timestamps():
    def segments(lexemes):
        return [{"text": "Да, конечно.", "words": lexemes}]

    assert timed_words(segments([{"word": " Да,", "start": 0.2, "end": 0.4},
                                 {"word": " конечно.", "start": 0.42, "end": 0.65}]), "mic", "word") == [
        {"source": "mic", "start": 0.2, "end": 0.4, "text": "Да,"},
        {"source": "mic", "start": 0.42, "end": 0.65, "text": "конечно."},
    ]
    with pytest.raises(ValueError, match="word timestamps"):
        timed_words(segments([]), "system", "word")
    with pytest.raises(KeyError, match="end"):
        timed_words(segments([{"text": "Да", "start": 0.2}]), "system", "text")


def test_topic_and_both_vocabularies_reach_whisper_but_not_names():
    context = {"call": {"language": "ru", "topic": "План", "terms": "события", "names": ["Пётр"]},
               "project": {"title": "Мост", "people": ["Анна"], "vocabulary": {"terms": "потоки"}},
               "common": {"terms": "время"}}
    full, fallback = whisper_context(context, "ru")
    for term in ["Мост", "План", "события", "потоки", "время"]:
        assert term in full
    assert "Мост" in fallback and "события" not in fallback
    assert "Пётр" not in full and "Анна" not in full


def test_fragment_embeddings_use_exclusive_edges_and_do_not_pad_with_overlap(monkeypatch):
    import numpy as np
    from sozvon_engine import audio, voices

    called = []
    def decode(_path, start, duration):
        called.append((start, duration))
        return np.ones(round(audio.SR * duration), dtype=np.float32)

    def embed(pieces):
        pcm = pieces[0]
        assert len(pcm) >= audio.SR * voices.MIN_PIECE
        assert (pcm[:-1] >= 0).all()
        return np.array([1.0, 0.0])

    monkeypatch.setattr(audio, "decode_span", decode)
    monkeypatch.setattr(voices, "embed", embed)
    turns = [(1.0, 3.0, "fragment"), (1.75, 2.55, "other")]
    assert len(voices.fragment_vectors("stub", turns, "fragment")) == 2
    assert np.asarray(called) == pytest.approx(np.asarray([(1, 0.75), (2.55, 0.45)]))
    called.clear()
    assert voices.fragment_vectors("stub", [(1.0, 3.0, "fragment"), (1.3, 2.8, "other")], "fragment") == []
    assert called == []
