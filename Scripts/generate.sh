#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export XDG_STATE_HOME="$PWD/.build/tuist/state"
export XDG_CACHE_HOME="$PWD/.build/tuist/cache"
export XDG_CONFIG_HOME="$PWD/.build/tuist/config"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"
export SWIFT_MODULECACHE_PATH="$PWD/.build/swift-module-cache"
exec tuist generate --no-open "$@"
