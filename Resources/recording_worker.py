"""Local recording processing. Imports model runtimes only for the requested stage."""
import argparse
import json
import math
import os
from pathlib import Path
import signal
import subprocess
import sys
import wave

active_child = None


def run_media(arguments):
    global active_child
    active_child = subprocess.Popen(arguments, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        output, error = active_child.communicate()
        if active_child.returncode:
            raise RuntimeError(error.decode("utf-8", errors="replace")[-1000:] or "音频处理失败")
        return output
    finally:
        active_child = None


def interrupted(signum, frame):
    if active_child is not None and active_child.poll() is None:
        active_child.terminate()
        try:
            active_child.wait(timeout=2)
        except subprocess.TimeoutExpired:
            active_child.kill()
    raise SystemExit(128 + signum)


def atomic_text(path, text):
    temporary = path.with_name(path.name + ".tmp-" + str(os.getpid()))
    try:
        temporary.write_text(text, encoding="utf-8")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def prepare_audio(directory, ffmpeg):
    tracks = json.loads((directory / ".tracks.json").read_text())
    if not tracks:
        raise ValueError("没有可保存的录音音轨。")
    arguments = [ffmpeg, "-nostdin", "-v", "error", "-y"]
    filters = []
    for index, track in enumerate(tracks):
        name = track["file"]
        if Path(name).name != name or not (directory / name).is_file():
            raise ValueError("录音音轨不存在或路径无效。")
        offset = float(track.get("offset", 0))
        if not math.isfinite(offset) or not 0 <= offset < 86400:
            raise ValueError("录音时间信息无效。")
        arguments += ["-i", str(directory / name)]
        filters.append(f"[{index}:a]aresample=48000,asetpts=PTS-STARTPTS,adelay={round(offset * 1000)}:all=1[a{index}]")
    if len(tracks) == 1:
        filters.append("[a0]anull[out]")
    else:
        inputs = "".join(f"[a{index}]" for index in range(len(tracks)))
        filters.append(f"{inputs}amix=inputs={len(tracks)}:duration=longest:normalize=0,alimiter=limit=0.95:level=false[out]")
    temporary = directory / ".录音处理中.m4a"
    try:
        run_media(arguments + ["-filter_complex", ";".join(filters), "-map", "[out]", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", str(temporary)])
        temporary.replace(directory / "录音.m4a")
    finally:
        temporary.unlink(missing_ok=True)


def diarize(directory, ffmpeg, segmentation, embedding):
    import numpy as np
    import sherpa_onnx
    temporary = directory / ".workbench-diarization.wav"
    try:
        run_media([ffmpeg, "-nostdin", "-v", "error", "-y", "-i", str(directory / "录音.m4a"), "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", str(temporary)])
        with wave.open(str(temporary), "rb") as source:
            samples = np.frombuffer(source.readframes(source.getnframes()), dtype="<i2").astype(np.float32) / 32768
        config = sherpa_onnx.OfflineSpeakerDiarizationConfig(
            segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
                pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(model=segmentation), num_threads=2),
            embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=embedding, num_threads=2),
            clustering=sherpa_onnx.FastClusteringConfig(num_clusters=-1, threshold=0.9),
            min_duration_on=0.3, min_duration_off=0.5)
        if not config.validate():
            raise RuntimeError("说话人模型配置无效，请重新准备本地模型。")
        detector = sherpa_onnx.OfflineSpeakerDiarization(config)
        result = detector.process(samples).sort_by_start_time()
        segments = [{"start": float(item.start), "end": float(item.end), "speaker": int(item.speaker)} for item in result]
        atomic_text(directory / ".workbench-speakers.json", json.dumps(segments, ensure_ascii=False))
        return {"speakers": len({item["speaker"] for item in segments})}
    finally:
        temporary.unlink(missing_ok=True)


def align_transcript(payload, speakers):
    speakers = sorted((item for item in speakers if math.isfinite(item["start"]) and math.isfinite(item["end"]) and item["end"] > item["start"]), key=lambda item: item["start"])
    labels = {}
    for item in speakers:
        if item["speaker"] not in labels:
            index = len(labels)
            labels[item["speaker"]] = chr(65 + index) if index < 26 else f"说话人 {index + 1}"

    def speaker_for(start, end):
        if not speakers:
            return None
        overlap = [(max(0, min(end, item["end"]) - max(start, item["start"])), item) for item in speakers]
        score, best = max(overlap, key=lambda item: item[0])
        if score > 0:
            return labels[best["speaker"]]
        distance, nearest = min((max(item["start"] - end, start - item["end"], 0), index) for index, item in enumerate(speakers))
        return labels[speakers[nearest]["speaker"]] if distance <= .35 else "未分辨"

    result = []
    for segment in payload.get("segments", []):
        words = segment.get("words") or [{"start": segment.get("start", 0), "end": segment.get("end", 0), "word": segment.get("text", "")}]
        for word in words:
            start, end = float(word["start"]), float(word["end"])
            text = word.get("word", "")
            if not text.strip() or not math.isfinite(start) or not math.isfinite(end) or end < start:
                continue
            label = speaker_for(start, end)
            if result and result[-1]["speaker"] == label and start - result[-1]["end"] <= 2.5:
                result[-1]["text"] += text
                result[-1]["end"] = max(end, result[-1]["end"])
            else:
                result.append({"start": max(0, start), "end": end, "speaker": label, "text": text})
    for item in result:
        item["text"] = item["text"].strip()
    return result


def render_transcript(segments):
    if not segments:
        return "未识别到清晰的人声。\n"
    lines = []
    for item in segments:
        seconds = int(item["start"])
        stamp = f"{seconds // 3600:02d}:{seconds // 60 % 60:02d}:{seconds % 60:02d}"
        label = f"{item['speaker']}：" if item["speaker"] is not None else ""
        lines.append(f"[{stamp}] {label}{item['text']}")
    return "\n".join(lines) + "\n"


def transcribe(directory, model, speaker_error):
    import mlx_whisper
    result = mlx_whisper.transcribe(str(directory / "录音.m4a"), path_or_hf_repo=model,
        temperature=0.0, word_timestamps=True, condition_on_previous_text=False,
        hallucination_silence_threshold=2, no_speech_threshold=.6, verbose=None)
    speaker_path = directory / ".workbench-speakers.json"
    speakers = [] if speaker_error or not speaker_path.is_file() else json.loads(speaker_path.read_text())
    segments = align_transcript(result, speakers)
    payload = {"segments": segments, "language": result.get("language", ""), "has_speakers": bool(speakers), "empty": not segments, "warning": speaker_error}
    atomic_text(directory / ".workbench-transcript.json", json.dumps(payload, ensure_ascii=False, indent=2))
    atomic_text(directory / "转写.txt", render_transcript(segments))
    return {"has_speakers": bool(speakers), "empty": not segments}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["prepare", "diarize", "transcribe"])
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--ffmpeg")
    parser.add_argument("--segmentation")
    parser.add_argument("--embedding")
    parser.add_argument("--model")
    parser.add_argument("--speaker-error", default="")
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    if args.command == "prepare":
        prepare_audio(args.directory, args.ffmpeg)
        result = {}
    elif args.command == "diarize":
        result = diarize(args.directory, args.ffmpeg, args.segmentation, args.embedding)
    else:
        result = transcribe(args.directory, args.model, args.speaker_error)
    print(json.dumps({"ok": True, **result}), flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(str(error), file=sys.stderr, flush=True)
        sys.exit(1)
