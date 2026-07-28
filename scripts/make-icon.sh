#!/usr/bin/env bash
# Generate assets/AppIcon.icns from the CoreGraphics icon generator.
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d)"
ICONSET="${WORK}/AppIcon.iconset"
mkdir -p "${ICONSET}" assets

echo "-> Rendering icon PNGs..."
swift scripts/make-icon.swift "${ICONSET}"

echo "-> Packing AppIcon.icns..."
iconutil -c icns "${ICONSET}" -o assets/AppIcon.icns

rm -rf "${WORK}"
echo "Wrote assets/AppIcon.icns"
