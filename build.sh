#!/usr/bin/env bash
# Release build + dist bundle assembly.
#
# Usage: ./build.sh --qt|--android|--all  (no default: bare invocation prints
# usage and builds nothing)
#
# --qt:      cargo build --release -p mailapp
#            Output: dist/mailclient/{bin/mailapp,qml/,resources/,VERSION}
# --android: native Compose Android APK --release (signed; needs android/key.properties)
#            Output: dist/mailclient-android/mailclient-native-<version>-release.apk
# --all:     both of the above
#
# The retired Flutter app has no target here; build it with the flutter CLI
# from flutter/ (see flutter/README.md).
# Works on Linux and in MSYS2/Git Bash on Windows (Qt path, see scripts/qt-env.sh).
set -euo pipefail
cd "$(dirname "$0")"

show_usage() {
    cat <<'EOF'
mailclient release build & packaging script

Usage: ./build.sh <target>

Available targets:
  --qt, --qml                  Build Qt/QML release bundle
                               Output: dist/mailclient/
  --android                    Build signed native Compose Android APK
                               Output: dist/mailclient-android/mailclient-native-<version>-release.apk
  --all                        Build both (Qt + native Android)
  -h, --help                   Show this help message

The retired Flutter app is built with the flutter CLI (see flutter/README.md).
EOF
}

if [ $# -eq 0 ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    show_usage
    exit 0
fi

target="$1"

write_version() {
    git rev-parse --short HEAD 2>/dev/null > "$1/VERSION" \
        || echo "unversioned" > "$1/VERSION"
}

# Versioned dist filename, e.g. mailclient-native-0.10.0+5-release.apk, read
# from the two version fields in the native build.gradle.kts.
native_version() {
    local name code
    name="$(grep -E '^\s*versionName' android/app/build.gradle.kts | sed 's/.*"\(.*\)".*/\1/')"
    code="$(grep -E '^\s*versionCode' android/app/build.gradle.kts | sed 's/[^0-9]*//g')"
    echo "${name}+${code}"
}

# A "signed" release build only carries the release signature when the
# keystore from key.properties actually exists: Gradle silently falls back
# to the public debug key otherwise, and Play Protect flags the result as
# harmful. Fail loudly instead of shipping that.
require_keystore() {
    local props="$1"
    [ -f "$props" ] || {
        echo "missing $props -- create a release keystore first:" >&2
        echo "  keytool -genkey -v -keystore ~/mailclient-release.jks -alias mailclient -keyalg RSA -keysize 2048 -validity 10000" >&2
        echo "then write storeFile/storePassword/keyAlias/keyPassword into $props (gitignored, never commit it)." >&2
        exit 1
    }
    local store
    # Strip CR: key.properties may carry CRLF line endings (Gradle tolerates
    # them, shell comparisons do not).
    store="$(grep -E '^storeFile=' "$props" | cut -d= -f2- | tr -d '\r' || true)"
    # Gradle's file() in app/build.gradle.kts resolves a relative storeFile
    # against the app module next to key.properties (android/app/). Absolute
    # paths (POSIX or a Windows drive letter) are taken as they are.
    case "$store" in
        /* | [A-Za-z]:*) ;;
        *) store="$(dirname "$props")/app/$store" ;;
    esac
    [ -n "$store" ] && [ -f "$store" ] || {
        echo "keystore not found at '$store' (storeFile in $props)." >&2
        exit 1
    }
}

build_qt() {
    # shellcheck source=scripts/qt-env.sh
    . ./scripts/qt-env.sh

    echo "==> cargo build --release -p mailapp"
    cargo build --release -p mailapp

    echo "==> assembling dist/mailclient"
    # A running instance keeps its Qt/Chromium files open, so this rm fails and
    # `set -e` would abort with a bare "Device or resource busy" after the bundle
    # was already half-deleted. Say what to do about it instead.
    if ! rm -rf dist/mailclient 2>/dev/null; then
        echo "cannot clear dist/mailclient -- files are in use." >&2
        echo "Close the running mailapp (its WebEngine process holds"          "resources/icudtl.dat) and run this again." >&2
        exit 1
    fi
    mkdir -p dist/mailclient/bin dist/mailclient/qml dist/mailclient/resources
    cp "target/release/mailapp$EXE_SUFFIX" dist/mailclient/bin/
    cp -r crates/mailapp/qml/* dist/mailclient/qml/
    cp -r resources/* dist/mailclient/resources/ 2>/dev/null || true
    write_version dist/mailclient

    # Unlike Linux (system Qt on the loader path), a Windows binary needs its Qt
    # DLLs, QML plugins and the WebEngine helper process copied in beside it.
    if [ -n "$EXE_SUFFIX" ]; then
        if [ -x "$QT_BIN_DIR/windeployqt.exe" ]; then
            echo "==> windeployqt"
            "$QT_BIN_DIR/windeployqt.exe" --release --qmldir crates/mailapp/qml \
                dist/mailclient/bin/mailapp.exe
        else
            echo "windeployqt not found next to qmake; dist/mailclient/bin will" \
                 "only run with Qt's bin/ on PATH." >&2
        fi
    fi

    cat <<EOF
Done. Run it with:
    ./dist/mailclient/bin/mailapp$EXE_SUFFIX
QML is embedded, with dist/mailclient/qml as filesystem fallback
(override: MAILCLIENT_QML_DIR=crates/mailapp/qml).
EOF

    if [ -z "$EXE_SUFFIX" ]; then
        cat <<'EOF'
Install to ~/.local:
    ./scripts/install-local.sh
EOF
    fi
}

build_android() {
    require_keystore android/key.properties
    echo "==> gradle assembleRelease (native Compose app)"
    # shellcheck source=scripts/gradle-env.sh
    . ./scripts/gradle-env.sh
    gradle_env_setup android || exit 1
    if [ -x "android/gradlew" ]; then
        (cd android && ./gradlew assembleRelease)
    else
        (cd android && bash gradlew assembleRelease)
    fi

    echo "==> assembling dist/mailclient-android"
    apk="android/app/build/outputs/apk/release/app-release.apk"
    [ -f "$apk" ] || { echo "expected apk at $apk -- build failed?" >&2; exit 1; }
    if ! rm -rf dist/mailclient-android 2>/dev/null; then
        echo "cannot clear dist/mailclient-android -- files are in use." >&2
        exit 1
    fi
    mkdir -p dist/mailclient-android
    cp "$apk" "dist/mailclient-android/mailclient-native-$(native_version)-release.apk"
    write_version dist/mailclient-android

    cat <<EOF
Done. APK available at:
    ./dist/mailclient-android/mailclient-native-$(native_version)-release.apk
Signed with the release keystore from android/key.properties.
EOF
}

case "$target" in
    --qt | --qml) build_qt ;;
    --android | --native | --native-apk) build_android ;;
    --all) build_qt; build_android ;;
    *)
        echo "Error: Unknown option '$target'" >&2
        echo "" >&2
        show_usage >&2
        exit 1
        ;;
esac
