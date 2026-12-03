#!/bin/bash
# Build relocatable companions for release archives; never boot a CI simulator.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

stage_products() {
  local platform="$1"
  local target="$root/CompanionApps/iOS/prebuilt/$platform"
  mkdir -p "$target"
  rm -rf "$target/Products"
  rsync -a \
    --exclude='/*/*.o' \
    --exclude='/*/*.swiftmodule' \
    --exclude='/*/*.dSYM' \
    "$root/.build-companion-release/$platform/Build/Products/" "$target/Products/"
  if [[ "$platform" == iphonesimulator ]]; then
    python3 "$root/scripts/sign-simulator-products.py" "$target/Products"
  fi
  python3 "$root/scripts/validate-companion-products.py" "$target/Products"
  git -C "$root" rev-parse HEAD >"$target/source-commit"
}

if [[ "${1:-all}" != android ]]; then
  "$root/CompanionApps/iOS/generate-protos.sh"
  (cd "$root/CompanionApps/iOS" && xcodegen generate)
  for platform in iphonesimulator iphoneos; do
    destination='generic/platform=iOS Simulator'
    architectures='arm64 x86_64'
    if [[ "$platform" == iphoneos ]]; then
      destination='generic/platform=iOS'
      architectures='arm64'
    fi
    xcodebuild build-for-testing \
      -project "$root/CompanionApps/iOS/AmooCompanion.xcodeproj" \
      -scheme AmooCompanion -destination "$destination" \
      -configuration Release -enableCodeCoverage NO GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
      -derivedDataPath "$root/.build-companion-release/$platform" \
      CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=NO "ARCHS=$architectures"
    stage_products "$platform"
  done
  # The macOS companion, for `--platform macos`. Unlike the iOS products it stays ad hoc signed:
  # a Mac runner must carry a signature to launch, and the signature is what grants its App Sandbox
  # the incoming-connection entitlement the gRPC server needs.
  xcodebuild build-for-testing \
    -project "$root/CompanionApps/iOS/AmooCompanion.xcodeproj" \
    -scheme AmooCompanionMac -destination 'generic/platform=macOS' \
    -configuration Release -enableCodeCoverage NO GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
    -derivedDataPath "$root/.build-companion-release/macosx" \
    ONLY_ACTIVE_ARCH=NO "ARCHS=arm64 x86_64"
  stage_products macosx
fi
android="$root/CompanionApps/Android"
jdk="$("$root/scripts/android-jdk.sh")"
if [[ -z "$jdk" ]]; then
  echo 'No supported JDK found for building the Android companion.' >&2
  exit 1
fi
(cd "$android" && JAVA_HOME="$jdk" ./gradlew -PamooReleaseCompanion :app:assembleRelease :app:assembleReleaseAndroidTest)
mkdir -p "$android/prebuilt"
cp "$android/app/build/outputs/apk/release/app-release.apk" "$android/prebuilt/app-debug.apk"
cp "$android/app/build/outputs/apk/androidTest/release/app-release-androidTest.apk" \
  "$android/prebuilt/app-debug-androidTest.apk"
git -C "$root" rev-parse HEAD >"$android/prebuilt/source-commit"
