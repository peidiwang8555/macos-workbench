#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path /private/tmp/workbench-swift-cache -framework IOKit Sources/SMC.swift Sources/FanController.swift Tests/ControllerTests.swift -o .build/controller-tests
.build/controller-tests
