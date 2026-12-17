"""End-to-end check using only the official public four-speaker Chinese fixture."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
runtime = json.loads((root / ".runtime/recording-runtime.json").read_text())
fixture = root / ".build/recording-downloads/four-speakers-zh.wav"
assert fixture.stat().st_size == 1819586, "Download the official public fixture first."
environment = {**os.environ, "HF_HUB_OFFLINE": "1", "PYTHONDONTWRITEBYTECODE": "1"}
measurements = {}
with tempfile.TemporaryDirectory(prefix="recording-model-test-", dir=root / ".build") as temporary:
    directory = Path(temporary)
    shutil.copyfile(fixture, directory / "公开四人样本.wav")
    (directory / ".tracks.json").write_text(json.dumps([{"file": "公开四人样本.wav", "offset": 0}]))
    common = ["--directory", str(directory), "--ffmpeg", runtime["ffmpeg"], "--model", runtime["model"],
              "--segmentation", runtime["segmentation"], "--embedding", runtime["embedding"]]
    for command in ["prepare", "diarize", "transcribe"]:
        python = runtime["speakerPython"] if command == "diarize" else runtime["whisperPython"]
        started = time.perf_counter()
        result = subprocess.run([python, str(root / "Resources/recording_worker.py"), command, *common],
                                env=environment, capture_output=True, text=True, timeout=180)
        assert result.returncode == 0, command + ": " + result.stderr[-2000:]
        measurements[command + "_seconds"] = round(time.perf_counter() - started, 3)
        print(command + ": " + result.stdout.strip(), flush=True)
    speakers = json.loads((directory / ".workbench-speakers.json").read_text())
    identities = {item["speaker"] for item in speakers}
    assert len(identities) == 4, f"Expected four voices, got {len(identities)}"
    def at(second):
        return next(item["speaker"] for item in speakers if item["start"] <= second <= item["end"])
    assert at(3) == at(23) == at(53), "first voice changed identity"
    assert at(15) == at(49), "third voice changed identity"
    assert at(29) == at(35), "fourth voice changed identity"
    assert len({at(3), at(9), at(15), at(29)}) == 4, "different speakers merged"
    payload = json.loads((directory / ".workbench-transcript.json").read_text())
    transcript = (directory / "转写.txt").read_text()
    assert payload["has_speakers"] and not payload["empty"]
    assert len(transcript) > 100 and all(f"{label}：" in transcript for label in "ABCD")
    measurements.update({"fixture": "sherpa-onnx public 0-four-speakers-zh.wav", "speakers": 4,
                         "paragraphs": len(payload["segments"]), "text_characters": len(transcript),
                         "speaker_identity_checks": "passed", "speaker_labels": ["A", "B", "C", "D"]})
    (root / ".build/recording-model-verification.json").write_text(json.dumps(measurements, ensure_ascii=False, indent=2))
    print("PASS: local audio preparation, four-speaker identity consistency, Chinese ASR and labelled text file.", flush=True)
    print(json.dumps(measurements, ensure_ascii=False), flush=True)
