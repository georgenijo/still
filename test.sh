#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
rm -f build/marks.json
swiftc -swift-version 6 -D TESTING Images.swift Library.swift Files.swift Marks.swift Grid.swift Stage.swift Viewer.swift App.swift Tests.swift -o build/Check
build/Check
