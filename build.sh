#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build dist
app="$PWD/dist/工具工作台.app"
signing_identity="${WORKBENCH_SIGNING_IDENTITY:-Apple Development}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Library/LaunchDaemons"
compiler=(xcrun swiftc -swift-version 5 -parse-as-library -O -module-cache-path /private/tmp/workbench-swift-cache -target arm64-apple-macos14.0)
"${compiler[@]}" -framework IOKit -framework Security Sources/SMC.swift Sources/FanController.swift Sources/ControlIPC.swift Sources/FanHelper.swift -o "$app/Contents/MacOS/WorkbenchFanHelper"
"${compiler[@]}" -framework IOKit -framework AppKit -framework SwiftUI -framework Charts -framework ServiceManagement -framework Carbon -framework Vision -framework AVFoundation -framework ScreenCaptureKit -framework CoreMedia -Xlinker -weak_framework -Xlinker Translation Sources/SMC.swift Sources/ControlIPC.swift Sources/WorkbenchModel.swift Sources/LoginLaunchService.swift Sources/ConsoleView.swift Sources/QuickConsoleView.swift Sources/StatusBarController.swift Sources/ScreenCore.swift Sources/ScreenHotkeys.swift Sources/SelectedTextReader.swift Sources/ScreenTools.swift Sources/PinWindow.swift Sources/TranslationWindow.swift Sources/ScreenToolsView.swift Sources/RecordingCore.swift Sources/NativeAudioCapture.swift Sources/RecordingService.swift Sources/RecordingToolsView.swift Sources/PermissionChecks.swift Sources/WorkbenchApp.swift -o "$app/Contents/MacOS/Workbench"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/com.windigo.workbench.fan-helper.plist "$app/Contents/Library/LaunchDaemons/"
cp Resources/recording_worker.py "$app/Contents/Resources/recording_worker.py"
if [[ -f .runtime/recording-runtime.json ]]; then
    cp .runtime/recording-runtime.json "$app/Contents/Resources/recording-runtime.json"
fi
xcrun swift -module-cache-path /private/tmp/workbench-swift-cache Scripts/MakeIcon.swift .build/Workbench.iconset
iconutil -c icns .build/Workbench.iconset -o "$app/Contents/Resources/Workbench.icns"
codesign --force --sign "$signing_identity" --options runtime --identifier com.windigo.workbench.fan-helper "$app/Contents/MacOS/WorkbenchFanHelper"
codesign --force --sign "$signing_identity" --options runtime --entitlements Resources/Workbench.entitlements --identifier com.windigo.workbench "$app"
codesign --verify --deep --strict "$app"
print "Built: $app"
