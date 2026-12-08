#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../mac"
swift build -c release --product OrchardVR
bin=$(swift build -c release --show-bin-path)
bundle=.build/OrchardVR.app
mkdir -p "$bundle/Contents/MacOS" "$HOME/Applications"
install -m 755 "$bin/OrchardVR" "$bundle/Contents/MacOS/OrchardVR"
install -m 644 Info.plist "$bundle/Contents/Info.plist"
codesign --force --options runtime --sign "Orisumi Development" "$bundle"
rsync -a --checksum --delete "$bundle/" "$HOME/Applications/OrchardVR.app/"
codesign --verify --deep --strict "$HOME/Applications/OrchardVR.app"
