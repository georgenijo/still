#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
swiftc -swift-version 6 -D TESTING Library.swift Viewer.swift App.swift Tests.swift -o build/Check
build/Check
