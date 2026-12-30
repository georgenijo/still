#!/bin/zsh
set -eu
cd "${0:A:h}"
app=build/Still.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
swift Icon.swift
iconutil -c icns build/Still.iconset -o "$app/Contents/Resources/Still.icns"
swiftc -target arm64-apple-macos14.0 -swift-version 6 -O Images.swift Library.swift Files.swift Card.swift Video.swift Marks.swift Grid.swift Stage.swift Compare.swift Look.swift Similar.swift Edits.swift Editing.swift Play.swift Viewer.swift App.swift -o "$app/Contents/MacOS/Still"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
