from sozvon_engine import voices


def test_clean_spans_cut_overlaps():
    diar = [(0, 5, "A"), (4, 8, "B"), (8, 12, "A")]
    assert voices.clean_spans(diar, "A") == [(0, 4), (8, 12)]
    assert voices.clean_spans(diar, "B") == [(5, 8)]
    assert voices.longest([(0, 50), (60, 100), (100, 101)]) == [(0, 50), (60, 70)]
