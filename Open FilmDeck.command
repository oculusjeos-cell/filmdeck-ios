#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ "$(uname -s)" != Darwin ]; then
    echo "Open this from the Git clone on a Mac with Xcode 26 or newer."
    exit 1
fi
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcodebuild -version
git remote get-url origin >/dev/null
bash ci_scripts/ci_post_clone.sh
open -a Xcode FilmDeck.xcodeproj
echo "In Xcode, open Product > Xcode Cloud > Create Workflow. Select FilmDeck."
echo "Choose manual builds, authorize only this repository, then start the first build."
