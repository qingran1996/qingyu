#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
exec swift "$@" --cache-path "$PWD/.build/cache" --disable-sandbox
