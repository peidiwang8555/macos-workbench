#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path /private/tmp/workbench-swift-cache -framework AppKit -framework Carbon -framework SwiftUI -framework IOKit -framework Vision Sources/SMC.swift Sources/ScreenCore.swift Sources/ScreenHotkeys.swift Tests/HotkeyTests.swift -o .build/hotkey-tests
.build/hotkey-tests
