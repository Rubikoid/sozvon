from sozvon_engine import i18n


def test_ui_texts_follow_app_language(monkeypatch):
    monkeypatch.setenv("SOZVON_UI_LANG", "en")
    assert i18n.t("install_done") == "Done"
    monkeypatch.setenv("SOZVON_UI_LANG", "ru_RU")
    assert i18n.t("install_done") == "Готово"


def test_every_message_has_both_languages():
    import string
    for key, (ru, en) in i18n.MESSAGES.items():
        fields = lambda s: {f for _, f, _, _ in string.Formatter().parse(s) if f}  # noqa: E731
        assert fields(ru) == fields(en), key
