from sozvon_engine import voices


def test_clean_spans_cut_overlaps():
    diar = [(0, 5, "A"), (4, 8, "B"), (8, 12, "A")]
    assert voices.clean_spans(diar, "A") == [(0, 4), (8, 12)]
    assert voices.clean_spans(diar, "B") == [(5, 8)]
    assert voices.longest([(0, 50), (60, 100), (100, 101)]) == [(0, 50), (60, 70)]


def test_cluster_vectors_embed_each_speaker_once(monkeypatch):
    calls = []

    def speech(path, spans):
        calls.append(spans)
        return [range(round((end - start) * voices.audio.SR)) for start, end in spans]

    monkeypatch.setattr(voices, "speech_of_spans", speech)
    monkeypatch.setattr(voices, "embed", len)
    turns = [(0, 1, "A"), (1, 2, "B"), (2, 3, "A")]
    assert voices.cluster_vectors("system.wav", turns) == {"A": 2, "B": None}
    assert calls == [[(0, 1), (2, 3)], [(1, 2)]]
