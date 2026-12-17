#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path /private/tmp/workbench-swift-cache -framework IOKit -framework AppKit -framework Carbon -framework Vision Sources/SMC.swift Sources/ScreenCore.swift Tests/ScreenToolsTests.swift -o .build/screen-tools-tests
.build/screen-tools-tests .build
