#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk}
export ANDROID_HOME=${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}

"$root/scripts/build-mac-app.sh"
(cd "$root/quest" && ./gradlew -q assembleDebug)
adb install -r "$root/quest/build/outputs/apk/debug/quest-debug.apk"
open "$HOME/Applications/OrchardVR.app"
adb shell am start -n dev.orchardvr/.WorkspaceActivity
