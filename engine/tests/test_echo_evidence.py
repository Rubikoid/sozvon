import numpy as np
import pytest

from sozvon_engine.echo_evidence import SAMPLE_RATE, evidence


def test_identical_delay_does_not_make_independent_speech_echo():
    rng = np.random.default_rng(56)
    far = np.zeros(SAMPLE_RATE * 3)
    independent = np.zeros_like(far)
    echo = np.zeros_like(far)
    first = SAMPLE_RATE
    delay = round(0.15 * SAMPLE_RATE)
    length = SAMPLE_RATE // 2
    far[first:first + length] = rng.normal(0, 0.1, length)
    independent[first + delay:first + delay + length] = rng.normal(0, 0.1, length)
    echo[first + delay:first + delay + length] = far[first:first + length] * 0.3
    assert evidence(echo, far, 0, 0, 1.15, 1.65)["delay"] == pytest.approx(0.15, abs=1 / SAMPLE_RATE)
    assert evidence(echo, far, 0, 0, 1.15, 1.65)["coherence"] > 0.99
    assert evidence(independent, far, 0, 0, 1.15, 1.65)["coherence"] < 0.15
    assert evidence(np.zeros_like(echo), far, 0, 0, 1.15, 1.65) is None
