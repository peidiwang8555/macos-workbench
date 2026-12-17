#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
project="$PWD"
support="$HOME/Library/Application Support/com.windigo.workbench/Recording"
whisper_python="$HOME/.local/share/uv/tools/mlx-whisper/bin/python"
whisper_model="$HOME/Library/Application Support/photographer-workbench/models/whisper-large-v3-turbo"
[[ -x "$whisper_python" && -f "$whisper_model/weights.safetensors" ]] || { print -u2 '没有找到既有本地 Whisper 环境。'; exit 1; }
mkdir -p .runtime "$support/models" .build/recording-downloads
if [[ ! -x "$support/runtime/bin/python" ]]; then
    uv venv --python "$whisper_python" "$support/runtime"
fi
uv pip install --python "$support/runtime/bin/python" 'sherpa-onnx==2.0.1' 'numpy==2.4.6'
archive="$project/.build/recording-downloads/segmentation.tar.bz2"
if [[ ! -f "$support/models/sherpa-onnx-pyannote-segmentation-3-0/model.onnx" ]]; then
    if [[ -f models/speakers/sherpa-onnx-pyannote-segmentation-3-0/model.onnx ]]; then
        cp -R models/speakers/sherpa-onnx-pyannote-segmentation-3-0 "$support/models/"
    else
    curl -fL --retry 2 --connect-timeout 15 --max-time 300 'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2' -o "$archive"
    "$whisper_python" - "$archive" "$support/models" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1], 'r:bz2') as archive:
    archive.extractall(sys.argv[2], filter='data')
PY
    fi
fi
embedding="$support/models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx"
if [[ ! -f "$embedding" ]]; then
    if [[ -f models/speakers/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx ]]; then
        cp models/speakers/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx "$embedding"
    else
    curl -fL --retry 2 --connect-timeout 15 --max-time 300 'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx' -o "$embedding.download"
    mv "$embedding.download" "$embedding"
    fi
fi
"$whisper_python" - "$project" "$support" "$whisper_python" "$whisper_model" <<'PY'
import json, pathlib, shutil, sys
root = pathlib.Path(sys.argv[1])
support = pathlib.Path(sys.argv[2])
config = dict(whisperPython=sys.argv[3], model=sys.argv[4],
    speakerPython=str(support / 'runtime/bin/python'),
    segmentation=str(support / 'models/sherpa-onnx-pyannote-segmentation-3-0/model.onnx'),
    embedding=str(support / 'models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx'),
    ffmpeg=shutil.which('ffmpeg'))
if not config['ffmpeg']:
    raise SystemExit('没有找到音频处理工具。')
for key, minimum in {'segmentation': 1_000_000, 'embedding': 39_593_761}.items():
    if pathlib.Path(config[key]).stat().st_size < minimum:
        raise SystemExit('模型下载不完整：' + key)
(root / '.runtime/recording-runtime.json').write_text(json.dumps(config, ensure_ascii=False, indent=2))
print('本地录音转写环境已准备。')
PY
