#!/bin/zsh
set -eu
cd "${0:A:h:h}"
exec xcodebuild -workspace AISync.xcworkspace -scheme AISync -destination 'platform=macOS' -derivedDataPath .build/DerivedData test "$@"
