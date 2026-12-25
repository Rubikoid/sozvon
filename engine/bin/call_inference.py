"""Local model worker: read one request file and return relative-time inference.

Swift owns the call, decisions, word attribution, replacements and persisted state.
No user or call directory is inferred from the request.
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from sozvon_engine import runtime


def main(request_path: Path, response_path: Path) -> int:
    runtime.prepare()
    from sozvon_engine.call_inference import inference

    try:
        model, revision, output = inference(json.loads(request_path.read_text()))
        response = dict(model=model, revision=revision, result=output)
        text = json.dumps(response, ensure_ascii=False, allow_nan=False)
    except Exception as error:  # worker boundary: a failed inference returns no partial result
        response_path.write_text(json.dumps(dict(failure=f"{type(error).__name__}: {error}")))
        return 1
    response_path.write_text(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]), Path(sys.argv[2])))
