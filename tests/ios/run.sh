#!/usr/bin/env bash
# Builds ios/Sources as a Swift package against a PAM Native core and runs the
# NfcModule XCTest suite on an iOS simulator. Needs macOS with Xcode.
#
#   tests/ios/run.sh <pam-native>/ios [work dir]
#
# The CoreNFC session and tags are test doubles (tests/ios/NfcModuleTests), so
# no NFC hardware is involved; the code compiles against the real CoreNFC SDK.
set -euo pipefail

plugin=$(cd "$(dirname "$0")/../.." && pwd)
sdk=$(cd "${1:?usage: tests/ios/run.sh <pam-native>/ios [work dir]}" && pwd)
work=${2:-$(mktemp -d)}

rm -rf "$work/package"
mkdir -p "$work/package/Sources/PamNfc" "$work/package/Tests"
cp "$plugin"/ios/Sources/*.swift "$work/package/Sources/PamNfc/"
cp -R "$plugin/tests/ios/NfcModuleTests" "$work/package/Tests/NfcModuleTests"
# PamNative calls into the C runtime of the app host; the core's shims stand in
# for it so the test bundle links.
cp -R "$sdk/Sources/PamNativeTestRuntimeShims" "$work/package/Sources/RuntimeShims"
cat > "$work/package/Package.swift" <<SWIFT
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PamNfc",
    platforms: [.iOS("15.0")],
    products: [.library(name: "PamNfc", targets: ["PamNfc"])],
    dependencies: [.package(path: "$sdk")],
    targets: [
        .target(
            name: "PamNfc",
            dependencies: [.product(name: "PamNative", package: "ios")],
            linkerSettings: [.linkedFramework("CoreNFC")]
        ),
        .target(name: "RuntimeShims", publicHeadersPath: "include"),
        .testTarget(name: "NfcModuleTests", dependencies: ["PamNfc", "RuntimeShims"]),
    ],
    swiftLanguageVersions: [.v5]
)
SWIFT

cd "$work/package"

# The module as the generated host builds it: Release, device SDK, iOS 15.0.
xcodebuild -quiet -scheme PamNfc -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/derived" CODE_SIGNING_ALLOWED=NO build

simulator=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
for runtime in sorted((r for r in runtimes if ".iOS-" in r), reverse=True):
    for device in runtimes[runtime]:
        if device["name"].startswith("iPhone"):
            print(device["udid"])
            raise SystemExit
raise SystemExit("no available iPhone simulator")
')
# Xcode names the scheme that holds the test target after the package when the
# package has more than one buildable target, and after the product otherwise.
scheme=$(xcodebuild -list -json | python3 -c '
import json, sys
schemes = json.load(sys.stdin)["workspace"]["schemes"]
print("PamNfc-Package" if "PamNfc-Package" in schemes else "PamNfc")
')
xcodebuild -scheme "$scheme" -destination "id=$simulator" \
    -derivedDataPath "$work/derived" CODE_SIGNING_ALLOWED=NO test
