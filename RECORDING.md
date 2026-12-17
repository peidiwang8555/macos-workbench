# 录音与转写

用户确定的范围：麦克风、系统声音可以分别选择，默认两者开启；选定保存目录，每条录音以开始时间创建子目录；停止后在后台处理，提供默认开启的自动转写开关及每条录音的手动转写按钮；文字按照说话人 A／B 与时间戳分段。

App 保留 Hardened Runtime，并通过 `Resources/Workbench.entitlements` 声明音频输入用途；这项声明不能替代用户在 macOS 中给予的麦克风授权。[Apple 音频输入说明](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input)

v0.5.0 起使用稳定的 Apple 开发签名，避免每次构建都因临时签名变化丢失旧授权。旧版迁移时可能仍需首次重新允许；之后申请前会先检查已有权限。需要核对 App 实际读回状态，不能只依据系统设置中的开启开关。不修改权限数据库或放宽签名约束。

## 本机依赖

- 转写：复用 `~/.local/share/uv/tools/mlx-whisper/bin/python`，MLX Whisper 0.4.3。
- 既有转写权重：`~/Library/Application Support/photographer-workbench/models/whisper-large-v3-turbo/`，约 1.6 GB。
- 新增运行环境：`~/Library/Application Support/com.windigo.workbench/Recording/runtime/`，sherpa-onnx 2.0.1、NumPy 2.4.6。
- 说话人模型：同一应用专用目录的 `models/`，pyannote segmentation 3.0 和 3D-Speaker ERes2Net。
- 音频转换：本机 `ffmpeg`。

运行 `zsh Scripts/setup-recording.sh` 准备依赖，并生成 `.runtime/recording-runtime.json`；构建脚本将配置和处理脚本复制到 App 的资源目录。新增环境放在应用专用目录，避免将 GUI 后台引擎放在受保护的文稿目录中。当前配置复用本机已有环境；移动 App 不会搬迁其外部模型，删除上述依赖目录后需重新准备。

## 文件与流程

选定根目录后，每次创建 `yyyy-MM-dd_HH-mm-ss` 文件夹；同秒冲突使用 `-02` 等后缀。独立音轨为 `麦克风.m4a`、`系统声音.m4a`，后台对齐与合并后生成 `录音.m4a`。采集音频统一转换为 48 kHz AAC、最多双声道保存，避免麦克风原始格式与编码器参数不兼容。

“上传录音”选择本地已有音频，在当前保存目录中按导入时间创建相同的时间文件夹。原文件保持不变，文件夹内保留 `原始录音.原扩展名`，再通过同一后台队列生成 `录音.m4a` 和 `转写.txt`。上传后总是自动转写，不受“停止后自动转写”开关影响；此开关仍只控制现场录音。尚未选择保存目录时，会先选择目录，再选择录音。历史记录显示上传来源和原文件名，支持同样的重试与重新转写。

隐藏的 `.tracks.json` 保存各音轨相对起点；合并时补齐时间差并保留较长音轨的末尾。文字处理先进行本地说话人区分，再调用本地 Whisper，按单词时间与说话人时间的重合关系生成 `转写.txt`。没有可靠选区归属的文字显示“未分辨”，不会按麦克风／系统音源硬分成 A／B。

`.workbench-recording.json` 保存录音状态；`.workbench-speakers.json`、`.workbench-transcript.json` 保存识别时间与标签。`.workbench-*.log` 保留本机失败诊断。原始音轨不会因为识别失败而删除；已有合并录音与文字通过临时文件替换，失败不会覆盖前一份合并录音。

自动关闭时，只进行音频保存和合并。手动转写、重试与自动转写共用串行后台队列。启动新录音时不会启动新的排队识别任务。正在执行的后台任务保持独立；界面仍可操作。退出应用会先保存当前录音，未完成的识别任务可在下次启动后手动继续。

## 模型来源与授权

- [Whisper](https://github.com/openai/whisper)：代码和模型权重采用 MIT 授权。
- [MLX Whisper 模型](https://huggingface.co/mlx-community/whisper-large-v3-turbo)：本机既有权重。
- [sherpa-onnx 说话人区分](https://k2-fsa.github.io/sherpa/onnx/speaker-diarization/models.html)：本机 CPU 推理；录音不会提交到该网站。
- pyannote segmentation 3.0 模型归档附带 CNRS 的 MIT LICENSE，保留在模型目录中。
- [3D-Speaker](https://github.com/modelscope/3D-Speaker)：项目采用 Apache-2.0；所用 ERes2Net 模型来自 sherpa-onnx 官方发布资源。

未接入云端收费转写 API。模型下载需要网络；应用识别阶段设置 `HF_HUB_OFFLINE=1`，使用明确的本地权重路径。

## 检查

`zsh test-recording.sh` 检查目录同秒冲突、重命名恢复、异常状态恢复、合成音调 AAC 写入、音轨对齐、合并失败保护，以及文字说话人归属。

公开模型检查使用 sherpa-onnx 官方 `0-four-speakers-zh.wav`，放在 `.build/recording-downloads/four-speakers-zh.wav` 后，运行既有 Whisper Python 执行 `Tests/check_recording_models.py`。检查包括四位说话人的回归身份一致性、中文识别和 A／B／C／D 文字文件，结果保存到 `.build/recording-model-verification.json`。它不使用私人录音，不能代表所有多人会议的准确率。
