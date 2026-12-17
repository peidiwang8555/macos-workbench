#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path /private/tmp/workbench-swift-cache -framework IOKit Sources/SMC.swift Sources/RecordingCore.swift Tests/RecordingCoreTests.swift -o .build/recording-tests
.build/recording-tests
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path /private/tmp/workbench-swift-cache -framework IOKit -framework AVFoundation -framework ScreenCaptureKit -framework CoreMedia Sources/SMC.swift Sources/RecordingCore.swift Sources/NativeAudioCapture.swift Tests/AudioWriterTests.swift -o .build/audio-writer-tests
.build/audio-writer-tests
PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 -m unittest discover -s Tests -p 'test_recording_worker.py'
