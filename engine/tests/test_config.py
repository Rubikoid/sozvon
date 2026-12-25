from sozvon_engine import config, paths


def test_settings_precedence(data):
    assert config.load(environ={}) == config.Settings(model="large-v3")
    (data / ".env").write_text("SOZVON_MODEL=gigaam-v4\nHF_TOKEN=file\n")
    assert config.load(environ={"SOZVON_MODEL": "", "HF_TOKEN": "process"}) == config.Settings(
        model="gigaam-v4", hf_token="process")


def test_threads_only_from_environment(data):
    (data / ".env").write_text("SOZVON_THREADS=8\n")
    assert config.load(environ={}).threads is None
    assert config.load(environ={"SOZVON_THREADS": "2"}).threads == 2
    assert config.load(environ={"SOZVON_THREADS": "x"}).threads is None


def test_data_dir_order(monkeypatch, tmp_path):
    monkeypatch.setenv("SOZVON_DATA_DIR", str(tmp_path / "new"))
    assert paths.data_dir() == tmp_path / "new"
    monkeypatch.delenv("SOZVON_DATA_DIR")
    monkeypatch.setenv("WHISPER_MCP_DIR", str(tmp_path / "old"))
    assert paths.data_dir() == paths.CODE_DIR, "from the repository: the engine folder"
