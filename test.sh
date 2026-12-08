#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build/module-cache
swiftc -module-cache-path "$PWD/.build/module-cache" \
    Sources/CanisterUpload/Inventory.swift Sources/CanisterUpload/Freispace.swift \
    Tests/CanisterUploadTests/*.swift -o .build/CanisterUploadTests
.build/CanisterUploadTests
