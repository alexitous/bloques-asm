#!/bin/sh
set -e
cd "$(dirname "$0")"
wat2wasm src/game.wat -o game.wasm
ls -l game.wasm
