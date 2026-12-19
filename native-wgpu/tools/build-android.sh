#!/usr/bin/env bash
set -euo pipefail
RIDGELINE_NATIVE_ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd)"
: "${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK directory}"
: "${JAVA_HOME:?Set JAVA_HOME to JDK 21}"
if [[ ! -x "$JAVA_HOME/bin/javac" ]]; then
 echo "JAVA_HOME must point to a full JDK 21 (javac is missing), not a JRE." >&2
 exit 69
fi
RIDGELINE_NDK="$ANDROID_HOME/ndk/29.0.14206865"
RIDGELINE_LLVM="$RIDGELINE_NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
RIDGELINE_CARGO="${RIDGELINE_CARGO:-cargo}"
RIDGELINE_ABIS="${RIDGELINE_ABIS:-arm64-v8a,armeabi-v7a}"
RIDGELINE_PROFILE="${RIDGELINE_PROFILE:-release}"
read -ra RIDGELINE_GRADLE_ARGS <<< "${RIDGELINE_GRADLE_PROPERTIES:-}"
# RIDGELINE_TESTS_NONBLOCKING=1 (the GitHub build): failed tests or lint are reported
# but the APK is still built; only a failed app build stops it. Locally they stop it.
RIDGELINE_NONBLOCKING="${RIDGELINE_TESTS_NONBLOCKING:-0}";RIDGELINE_CHECKS_FAILED=()
# RIDGELINE_SKIP_CHECKS=1: the APK only (the GitHub build runs the checks in a step of its own, after the APK is saved).
RIDGELINE_SKIP="${RIDGELINE_SKIP_CHECKS:-0}"
checks(){ if [[ "$RIDGELINE_NONBLOCKING" == 1 ]];then "$@"||RIDGELINE_CHECKS_FAILED+=("$1 ${*: -1}");else "$@";fi;}
# RIDGELINE_KEEP_SYMBOLS=1 (the Play bundle): the libraries keep their symbol table; the
# Android build strips the copy in the app and keeps the table for Play Console's crash
# reports (release's ndk.debugSymbolLevel).
RIDGELINE_KEEP="${RIDGELINE_KEEP_SYMBOLS:-0}";[[ "$RIDGELINE_KEEP" == 1 ]]&&export CARGO_PROFILE_RELEASE_STRIP=none
case "$RIDGELINE_PROFILE" in release) RIDGELINE_RELEASE_FLAG=(--release);; debug) RIDGELINE_RELEASE_FLAG=();; *) exit 2;; esac
node "$RIDGELINE_NATIVE_ROOT/tools/package-assets.mjs"
[[ "$RIDGELINE_SKIP" == 1 ]]||checks "$RIDGELINE_CARGO" test --locked --manifest-path "$RIDGELINE_NATIVE_ROOT/Cargo.toml" --workspace
IFS=',' read -ra RIDGELINE_ABI_LIST <<< "$RIDGELINE_ABIS"
for RIDGELINE_ABI in "${RIDGELINE_ABI_LIST[@]}"; do
 case "$RIDGELINE_ABI" in
  arm64-v8a) RIDGELINE_TARGET=aarch64-linux-android; export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384";export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$RIDGELINE_LLVM/aarch64-linux-android26-clang";;
  armeabi-v7a) RIDGELINE_TARGET=armv7-linux-androideabi; export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384";export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER="$RIDGELINE_LLVM/armv7a-linux-androideabi26-clang";;
  x86_64) RIDGELINE_TARGET=x86_64-linux-android; export CARGO_TARGET_X86_64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384";export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$RIDGELINE_LLVM/x86_64-linux-android26-clang";;
  *) echo 'Only tested ABI toolchains are supported: arm64-v8a, armeabi-v7a, x86_64' >&2; exit 2;;
 esac
 "$RIDGELINE_CARGO" build --locked --manifest-path "$RIDGELINE_NATIVE_ROOT/Cargo.toml" -p ridgeline-renderer --target "$RIDGELINE_TARGET" "${RIDGELINE_RELEASE_FLAG[@]}"
 RIDGELINE_LIB_DIR="$RIDGELINE_NATIVE_ROOT/android/app/src/main/jniLibs/$RIDGELINE_ABI"
 mkdir -p "$RIDGELINE_LIB_DIR"
 cp "$RIDGELINE_NATIVE_ROOT/target/$RIDGELINE_TARGET/$RIDGELINE_PROFILE/libridgeline_renderer.so" "$RIDGELINE_LIB_DIR/"
 [[ "$RIDGELINE_KEEP" == 1 ]]||"$RIDGELINE_LLVM/llvm-strip" --strip-unneeded "$RIDGELINE_LIB_DIR/libridgeline_renderer.so"
done
# Incremental APK ZIPs can retain deleted Full-pack bodies as unused bytes.
# Recreate packaging only; compilation and dependency caches remain reusable.
# Device checkpoints use the non-debuggable "performance" build type: ART fully
# optimizes app code and CheckJNI is off. RIDGELINE_BUILD_TYPE=debug keeps the
# debuggable build for instrumentation/debugging. Tests and lint run on debug.
RIDGELINE_BUILD_TYPE="${RIDGELINE_BUILD_TYPE:-performance}"
case "$RIDGELINE_BUILD_TYPE" in performance) RIDGELINE_VARIANT=Performance;; debug) RIDGELINE_VARIANT=Debug;; *) exit 2;; esac
rm -rf -- "$RIDGELINE_NATIVE_ROOT/android/app/build/intermediates/incremental/package$RIDGELINE_VARIANT" "$RIDGELINE_NATIVE_ROOT/android/app/build/outputs/apk/$RIDGELINE_BUILD_TYPE"
RIDGELINE_GRADLEW="${RIDGELINE_GRADLE:-$RIDGELINE_NATIVE_ROOT/android/gradlew}"
if [[ "$RIDGELINE_NONBLOCKING" == 1 ]]; then
 # The app first, so a failing test or lint cannot stop it; then the checks.
 "$RIDGELINE_GRADLEW" --max-workers="${RIDGELINE_GRADLE_WORKERS:-2}" -p "$RIDGELINE_NATIVE_ROOT/android" -PridgelineAbis="$RIDGELINE_ABIS" "${RIDGELINE_GRADLE_ARGS[@]}" ":app:assemble$RIDGELINE_VARIANT"
 [[ "$RIDGELINE_SKIP" == 1 ]]||checks "$RIDGELINE_GRADLEW" --continue --max-workers="${RIDGELINE_GRADLE_WORKERS:-2}" -p "$RIDGELINE_NATIVE_ROOT/android" -PridgelineAbis="$RIDGELINE_ABIS" "${RIDGELINE_GRADLE_ARGS[@]}" :app:testDebugUnitTest :app:lintDebug
else
 "$RIDGELINE_GRADLEW" --max-workers="${RIDGELINE_GRADLE_WORKERS:-2}" -p "$RIDGELINE_NATIVE_ROOT/android" -PridgelineAbis="$RIDGELINE_ABIS" "${RIDGELINE_GRADLE_ARGS[@]}" :app:testDebugUnitTest :app:lintDebug ":app:assemble$RIDGELINE_VARIANT"
fi
# Freeze a reviewable artifact; never rebuild a file while it is being installed.
mkdir -p "$RIDGELINE_NATIVE_ROOT/artifacts"
cp "$RIDGELINE_NATIVE_ROOT/android/app/build/outputs/apk/$RIDGELINE_BUILD_TYPE/app-$RIDGELINE_BUILD_TYPE.apk" "$RIDGELINE_NATIVE_ROOT/artifacts/Ridgeline-Native-$RIDGELINE_VARIANT.apk"
sha256sum "$RIDGELINE_NATIVE_ROOT/artifacts/Ridgeline-Native-$RIDGELINE_VARIANT.apk"
for RIDGELINE_FAILED in "${RIDGELINE_CHECKS_FAILED[@]}"; do echo "::warning::Checks failed ($RIDGELINE_FAILED); the APK was built anyway. See the log above."; done
