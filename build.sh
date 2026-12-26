#!/bin/zsh
set -eu
# Usage: zsh build.sh [output-directory]
destination="${1:-$PWD/build}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd -P)"
cd "$(dirname "$0")"
out="$destination/Flow.app"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources" .build/cache
cp Info.plist "$out/Contents/"
cp Flow.icns "$out/Contents/Resources/"
minimum=$(/usr/bin/plutil -extract LSMinimumSystemVersion raw -o - Info.plist)
xcrun swiftc -O -module-cache-path "$PWD/.build/cache" Intent.swift Training/main.swift -o .build/train
.build/train Training/questions.txt "$out/Contents/Resources/Assistant.plist"
sources=(RelayEngine.swift RelayPanel.swift Routes.swift Community.swift NetworkAudit.swift AuditPane.swift PathReport.swift ShieldViews.swift Resolvers.swift AutoDNS.swift SiteCheck.swift Shield.swift ShieldPane.swift Distribution.swift Updates.swift Intent.swift Assistant.swift Knowledge.swift Chat.swift Services.swift StatusHelp.swift Diagnostics.swift Panel.swift Tray.swift Controls.swift Proxy.swift Settings.swift main.swift)
for cpu in arm64 x86_64; do
  xcrun clang -O2 -target "$cpu-apple-macos$minimum" -c DNSService/transport.c -o ".build/transport-$cpu.o"
  xcrun swiftc -O -swift-version 5 -target "$cpu-apple-macos$minimum" \
    -module-cache-path "$PWD/.build/cache" -import-objc-header DNSService/transport.h \
    Resolvers.swift DNSService/*.swift ".build/transport-$cpu.o" -lcurl -o ".build/FlowDNS-$cpu"
  echo "Flow • $cpu • macOS $minimum+"
  xcrun swiftc -O -whole-module-optimization -swift-version 5 \
    -module-cache-path "$PWD/.build/cache" -target "$cpu-apple-macos$minimum" \
    "${sources[@]}" -o ".build/Flow-$cpu"
done
mkdir -p "$out/Contents/Library/LaunchDaemons"
cp DNSService/local.flow.networkpanel.dnsrelay.plist "$out/Contents/Library/LaunchDaemons/"
helper="$out/Contents/MacOS/FlowDNS"
xcrun lipo -create .build/FlowDNS-arm64 .build/FlowDNS-x86_64 -output "$helper"
codesign --force --sign - --identifier local.flow.networkpanel.dnsrelay "$helper"
"$helper" --self-test
binary="$out/Contents/MacOS/Flow"
xcrun lipo -create .build/Flow-arm64 .build/Flow-x86_64 -output "$binary"
# Validate every embedded Mach-O without launching the Intel slice under Rosetta.
for component in "$out"/Contents/**/*(.); do
  [[ "$component" == "$binary" || "$(/usr/bin/file -b "$component")" == *Mach-O* ]] || continue
  architectures="$(xcrun lipo -archs "$component")"
  for cpu in arm64 x86_64; do
    [[ " $architectures " == *" $cpu "* ]] || { echo "Missing $cpu in $component" >&2; exit 1; }
  done
done
codesign --force --sign - --identifier local.flow.networkpanel "$out"
codesign --verify --strict "$out"
echo "$out"
