#!/usr/bin/env bash
# Builds the react-native-swiftmmkv E2E app for Android, runs it, and reports results.
#
# Usage: scripts/run-android.sh
set -euo pipefail

cd "$(dirname "$0")/.."
package="dev.swiftmmkv.rn.e2e"
results="/data/data/$package/files/e2e-results.json"

abi=$(adb shell getprop ro.product.cpu.abi | tr -d '\r')
[ -n "$abi" ] || { echo "No Android device or emulator is connected." >&2; exit 2; }

[ -d node_modules ] || npm install
../../packages/react-native-swiftmmkv/android/scripts/build-android-swift.sh "$abi"
npx expo prebuild --platform android
(cd android && ./gradlew assembleRelease "-PreactNativeArchitectures=$abi" --console=plain | tail -n 3)

adb uninstall "$package" > /dev/null 2>&1 || true
adb install android/app/build/outputs/apk/release/app-release.apk > /dev/null
adb shell am start -n "$package/.MainActivity" > /dev/null

local_results=$(mktemp)
trap 'rm -f "$local_results"' EXIT
for _ in $(seq 1 60); do
  if adb shell "run-as $package cat files/e2e-results.json" > "$local_results" 2>/dev/null && [ -s "$local_results" ]; then
    break
  fi
  sleep 1
done
[ -s "$local_results" ] || { echo "The app did not report any results." >&2; exit 1; }
node scripts/report.js "$local_results"
