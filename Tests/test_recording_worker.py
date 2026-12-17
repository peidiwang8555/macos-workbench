import importlib.util
import json
import math
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest
import wave

spec = importlib.util.spec_from_file_location("recording_worker", Path(__file__).parents[1] / "Resources" / "recording_worker.py")
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)


class TranscriptTests(unittest.TestCase):
    def test_labels_follow_first_voice_not_model_id(self):
        voices = [{"start": 0, "end": 1, "speaker": 7}, {"start": 1, "end": 3, "speaker": 2}]
        text = {"segments": [{"words": [{"start": .1, "end": .8, "word": "你好。"}, {"start": 1.2, "end": 2, "word": "早上好。"}]}]}
        result = worker.align_transcript(text, voices)
        self.assertEqual([part["speaker"] for part in result], ["A", "B"])

    def test_boundary_uses_most_overlap_and_preserves_spaces(self):
        voices = [{"start": 0, "end": 1, "speaker": 0}, {"start": 1, "end": 4, "speaker": 1}]
        text = {"segments": [{"words": [{"start": .9, "end": 1.4, "word": " Hello"}, {"start": 1.4, "end": 2, "word": " world!"}]}]}
        result = worker.align_transcript(text, voices)
        self.assertEqual(len(result), 1)
        self.assertEqual((result[0]["speaker"], result[0]["text"]), ("B", "Hello world!"))

    def test_silence_does_not_get_a_distant_speaker(self):
        text = {"segments": [{"start": 20, "end": 21, "text": "不确定的文字"}]}
        result = worker.align_transcript(text, [{"start": 0, "end": 1, "speaker": 0}])
        self.assertEqual(result[0]["speaker"], "未分辨")

    def test_missing_diarization_keeps_plain_segments(self):
        result = worker.align_transcript({"segments": [{"start": 1, "end": 2, "text": "测试"}]}, [])
        self.assertEqual(result[0]["speaker"], None)
        self.assertEqual(worker.render_transcript(result), "[00:00:01] 测试\n")

    def test_empty_transcript_is_not_invented(self):
        self.assertEqual(worker.align_transcript({"segments": []}, []), [])
        self.assertIn("未识别到", worker.render_transcript([]))


@unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg is required for audio file tests")
class AudioFileTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.ffmpeg = shutil.which("ffmpeg")

    def tearDown(self):
        self.temporary.cleanup()

    def tone(self, name, seconds, frequency):
        with wave.open(str(self.root / name), "wb") as output:
            output.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
            output.writeframes(b"".join(struct.pack("<h", round(4000 * math.sin(2 * math.pi * frequency * i / 16000))) for i in range(round(seconds * 16000))))

    def test_mix_retains_source_offsets_and_tail(self):
        self.tone("麦克风.wav", 1, 440)
        self.tone("系统.wav", 2, 880)
        (self.root / ".tracks.json").write_text(json.dumps([{"file": "麦克风.wav", "offset": .25}, {"file": "系统.wav", "offset": 0}]))
        worker.prepare_audio(self.root, self.ffmpeg)
        data = subprocess.check_output([self.ffmpeg, "-v", "error", "-i", str(self.root / "录音.m4a"), "-ar", "16000", "-ac", "1", "-f", "s16le", "pipe:1"])
        self.assertGreaterEqual(len(data) / 32000, 1.95)
        self.assertLess(len(data) / 32000, 2.15)
        samples = struct.unpack("<" + "h" * (len(data) // 2), data)
        early = sum(value * value for value in samples[800:2400])
        both = sum(value * value for value in samples[8000:9600])
        tail = sum(value * value for value in samples[24000:25600])
        self.assertGreater(both, early * 1.45)
        self.assertGreater(tail, early * .6)

    def test_failed_mix_preserves_existing_recording(self):
        existing = self.root / "录音.m4a"
        existing.write_bytes(b"earlier recording")
        (self.root / ".tracks.json").write_text(json.dumps([{"file": "missing.wav", "offset": 0}]))
        with self.assertRaises((ValueError, RuntimeError)):
            worker.prepare_audio(self.root, self.ffmpeg)
        self.assertEqual(existing.read_bytes(), b"earlier recording")

    def test_track_cannot_escape_recording_folder(self):
        (self.root / ".tracks.json").write_text(json.dumps([{"file": "../outside.wav", "offset": 0}]))
        with self.assertRaises(ValueError):
            worker.prepare_audio(self.root, self.ffmpeg)


if __name__ == "__main__":
    unittest.main()
