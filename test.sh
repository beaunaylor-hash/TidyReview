#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
mkdir -p .build
xcrun swiftc -swift-version 5 Sources/Review.swift Sources/FolderExamples.swift Tests/main.swift -o .build/test-organizer
.build/test-organizer
