#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build
# Use the real app delegate with a test entry point, without launching its SwiftUI Window scene.
sed 's/@main enum WorkbenchMain/enum WorkbenchMain/' Sources/WorkbenchApp.swift > .build/WorkbenchAppForStartupTests.swift
sources=(Sources/*.swift)
sources=(${sources:#Sources/FanHelper.swift})
sources=(${sources:#Sources/WorkbenchApp.swift})
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path /private/tmp/workbench-swift-cache -target arm64-apple-macos14.0 -framework IOKit -framework AppKit -framework SwiftUI -framework Charts -framework ServiceManagement -framework Carbon -framework Vision -framework AVFoundation -framework ScreenCaptureKit -framework CoreMedia -Xlinker -weak_framework -Xlinker Translation "${sources[@]}" .build/WorkbenchAppForStartupTests.swift Tests/MenuBarStartupTests.swift -o .build/menu-bar-startup-tests
.build/menu-bar-startup-tests
