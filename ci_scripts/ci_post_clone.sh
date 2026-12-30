#!/bin/bash
# Shared by Xcode Cloud, GitHub Actions and the local Mac setup.
set -euo pipefail
cd "$(dirname "$0")/.."
tools=$(mktemp -d)
trap 'if [[ -d "$tools" && "$tools" == */tmp.* ]]; then rm -rf -- "$tools"; fi' EXIT
curl --fail --silent --show-error --location --retry 5 --retry-all-errors --retry-delay 5 \
  'https://github.com/yonaskolb/XcodeGen/releases/download/2.49.0/xcodegen.zip' -o "$tools/xcodegen.zip"
printf '%s  %s\n' 'ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53' "$tools/xcodegen.zip" | shasum -a 256 -c
# Keep share/xcodegen next to bin. XcodeGen reads its target presets there.
unzip -q "$tools/xcodegen.zip" -d "$tools"
"$tools/xcodegen/bin/xcodegen" generate
test -f FilmDeck.xcodeproj/xcshareddata/xcschemes/FilmDeck.xcscheme
