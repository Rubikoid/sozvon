"""Whisper fallback retry and the shared segment filter."""
from sozvon_engine import whisper


class FakeWhisper:
    def __init__(self, answers):
        self.answers = answers
        self.prompts = []

    def __call__(self, audio, path_or_hf_repo, language, initial_prompt=None, **kw):
        self.prompts.append(initial_prompt)
        return {"segments": [{"text": t} for t in self.answers[len(self.prompts) - 1]]}


def test_garbage_with_long_prompt_triggers_retry(monkeypatch):
    garbage = "ru, c'f-5,2,0,6," + "0," * 150  # as in a real failure with a 196-token prompt
    fake = FakeWhisper([[garbage], ["Привет, пока."]])
    monkeypatch.setattr(whisper, "_transcribe", fake)
    segs, used = whisper.whisper_with_fallback("a.wav", "repo", "ru", "длинная подсказка", "короткая")
    assert used == "короткая"
    assert fake.prompts == ["длинная подсказка", "короткая"]
    assert segs[0]["text"] == "Привет, пока."


def test_normal_result_no_retry(monkeypatch):
    fake = FakeWhisper([["Нормальный текст звонка."]])
    monkeypatch.setattr(whisper, "_transcribe", fake)
    segs, used = whisper.whisper_with_fallback("a.wav", "repo", "ru", "подсказка", "короткая")
    assert used == "подсказка" and len(fake.prompts) == 1


def test_no_retry_when_prompts_equal(monkeypatch):
    fake = FakeWhisper([["ерсти" * 30]])
    monkeypatch.setattr(whisper, "_transcribe", fake)
    _, used = whisper.whisper_with_fallback("a.wav", "repo", "ru", "та же", "та же")
    assert len(fake.prompts) == 1
