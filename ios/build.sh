#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tools="$(mktemp -d)"
trap 'rm -rf "$tools"' EXIT

cd "$root/core"
go build -o "$tools/" golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
export PATH="$tools:$PATH"
mkdir -p "$root/ios/Frameworks"
gomobile bind -target "${ISP_IOS_TARGETS:-ios,iossimulator}" -iosversion 16.0 \
  -tags with_gvisor -o "$root/ios/Frameworks/Iosbridge.xcframework" ./iosbridge

cd "$root/ios"
xcodegen generate
