#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="usee"
BUNDLE_ID="com.tiara.foodcourt"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BUILD_ARGS=(
    -project "$ROOT_DIR/usee.xcodeproj"
    -scheme "$APP_NAME"
    -configuration Debug
    -destination "platform=macOS,arch=$(uname -m)"
)

# Resolve the product using Xcode's project and Derived Data settings.
BUILD_DIR=$(xcodebuild "${BUILD_ARGS[@]}" -showBuildSettings | awk '/^[[:space:]]+TARGET_BUILD_DIR = / && !found { sub(/^[[:space:]]+TARGET_BUILD_DIR = /, ""); print; found=1 }')
[[ -n "$BUILD_DIR" ]] || { echo "Could not find the Xcode build directory" >&2; exit 1; }
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

pkill -x "$APP_NAME" >/dev/null 2>&1 || true

xcodebuild "${BUILD_ARGS[@]}" build

open_app() {
    /usr/bin/open -n "$APP_BUNDLE"
}

case "$MODE" in
    run)
        open_app
        ;;
    --debug|debug)
        lldb -- "$APP_BINARY"
        ;;
    --logs|logs)
        open_app
        /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
        ;;
    --telemetry|telemetry)
        open_app
        /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
        ;;
    --verify|verify)
        open_app
        sleep 1
        pgrep -x "$APP_NAME" >/dev/null
        ;;
    *)
        echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
        exit 2
        ;;
esac
