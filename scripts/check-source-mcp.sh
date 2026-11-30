#!/bin/sh
set -eu

ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT_DIR"

swift build --disable-sandbox --product lectern
BIN_DIR=$(swift build --disable-sandbox --product lectern --show-bin-path)
LECTERN_MCP_EXECUTABLE="$BIN_DIR/lectern" swift test --disable-sandbox --filter SourceMCPProcessTests
