#!/bin/bash
# Builds the one-off repeat converter from the app's own parser and runs it.
#   tools/convert-repeats/run.sh <library folder> --dry-run
#   tools/convert-repeats/run.sh <library folder> --backup ~/brownie-backups
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${TMPDIR:-/tmp}/brownie-convert-repeats"
xcrun swiftc -O -o "$out" \
  tools/convert-repeats/main.swift \
  MeditationApp/MeditationParser.swift \
  MeditationApp/MeditationModels.swift \
  MeditationApp/AudioRenderer.swift
"$out" "$@"
