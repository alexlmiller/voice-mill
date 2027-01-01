#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
root=$(python3 scripts/apple-storage.py root)
swiftc -parse-as-library -module-cache-path "$root/mac-cache" Tests/LayoutLab/Layout.swift -o "$root/layout"
swiftc -parse-as-library -module-cache-path "$root/mac-cache" Tests/FormatLab/Apple.swift -o "$root/prose"
echo "$root/layout"
