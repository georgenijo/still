#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
rm -f build/marks.json build/edits.json
swiftc -target arm64-apple-macos14.0 -swift-version 6 -D TESTING Images.swift Library.swift Files.swift Card.swift Video.swift Marks.swift Grid.swift Stage.swift Compare.swift Look.swift Similar.swift Edits.swift Editing.swift Play.swift Viewer.swift App.swift Tests.swift -o build/Check
build/Check
