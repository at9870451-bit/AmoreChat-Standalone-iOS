#!/usr/bin/env bash
# macOS host only: no simulator, XCTest, user exports, credentials or network.
# The only input archive is generated below; do not add a user-ZIP argument.
set -euo pipefail
if [[ $# -ne 0 ]]; then
  printf '%s\n' 'native_selfcheck: no input arguments are accepted' >&2
  exit 64
fi
if [[ "$(uname -s)" != Darwin ]]; then
  printf '%s\n' 'native_selfcheck: macOS with Xcode command-line tools is required' >&2
  exit 69
fi
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
command -v python3 >/dev/null
command -v xcrun >/dev/null
WORK="$(mktemp -d "${TMPDIR:-/tmp}/amore-native-selfcheck.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$WORK/tmp" "$WORK/module-cache"
# Contain production preview directories and NSFileCoordinator staging, too.
export TMPDIR="$WORK/tmp/"
python3 "$ROOT/scripts/make_deepseek_fixture.py" "$WORK/synthetic.zip" > "$WORK/fixture-counts.json"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
ARCH="$(uname -m)"
# Production resources already guard iOS-only file protection with #if os(iOS).
# No production source copies, logic replacements, or host shims are used.
SOURCES=(
  "$ROOT/AmoreChat/Core/DeepSeekImportZIP.swift"
  "$ROOT/AmoreChat/Core/DeepSeekImport.swift"
  "$ROOT/AmoreChat/Core/DeepSeekImportResources.swift"
  "$ROOT/AmoreChat/Core/ChatModels.swift"
  "$ROOT/AmoreChat/Core/WebSource.swift"
  "$ROOT/AmoreChat/Core/ContextCompactionState.swift"
  "$ROOT/AmoreChat/Core/ChatArchive.swift"
  "$ROOT/AmoreChat/Core/ChatArchiveSnapshot.swift"
  "$ROOT/AmoreChat/Core/LocalDocumentImport.swift"
  "$ROOT/scripts/native_selfcheck.swift"
)
xcrun --sdk macosx swiftc \
  -parse-as-library -swift-version 5 -sdk "$SDK" \
  -target "${ARCH}-apple-macosx14.0" \
  -module-cache-path "$WORK/module-cache" \
  -module-name AmoreChatNativeSelfCheck \
  "${SOURCES[@]}" -o "$WORK/native-selfcheck"
"$WORK/native-selfcheck" "$WORK/synthetic.zip" "$WORK"

# Compile the production auth state machine and bounded HTTP client. URLProtocol
# intercepts every request; in-memory persistence contains synthetic values only.
xcrun --sdk macosx swiftc \
  -parse-as-library -swift-version 5 -sdk "$SDK" \
  -target "${ARCH}-apple-macosx14.0" \
  -module-cache-path "$WORK/module-cache" \
  -module-name AmoreChatNativeAuthSelfCheck \
  "$ROOT/AmoreChat/Core/BackendPublicConfig.swift" \
  "$ROOT/AmoreChat/Core/BackgroundRefreshPolicy.swift" \
  "$ROOT/AmoreChat/Core/BackgroundPublicConfigStore.swift" \
  "$ROOT/AmoreChat/Core/BackendAPI.swift" \
  "$ROOT/AmoreChat/Core/BackendAuthStore.swift" \
  "$ROOT/AmoreChat/Core/AuthSessionPersistence.swift" \
  "$ROOT/AmoreChat/Core/BackendCDNVerification.swift" \
  "$ROOT/AmoreChat/Core/ModelNoRedirect.swift" \
  "$ROOT/AmoreChat/Core/ChatModels.swift" \
  "$ROOT/AmoreChat/Core/WebSource.swift" \
  "$ROOT/AmoreChat/Core/ContextCompactionState.swift" \
  "$ROOT/AmoreChat/Core/ChatHTTPFailurePolicy.swift" \
  "$ROOT/AmoreChat/Core/ServerChatAuthorization.swift" \
  "$ROOT/scripts/native_auth_selfcheck.swift" -o "$WORK/native-auth-selfcheck"
"$WORK/native-auth-selfcheck"

# Pure Foundation window budgets: no UIKit layout or simulator is involved.
xcrun --sdk macosx swiftc -O -D VISIBLE_MESSAGE_SYNTHETIC \
  -parse-as-library -swift-version 5 -sdk "$SDK" \
  -target "${ARCH}-apple-macosx14.0" -module-cache-path "$WORK/module-cache" \
  "$ROOT/AmoreChat/UI/VisibleMessageWindow.swift" \
  "$ROOT/Tests/VisibleMessageWindowSynthetic.swift" -o "$WORK/native-window-selfcheck"
"$WORK/native-window-selfcheck"

# Production one-pass planner, bounded incremental summaries and archive overlays.
xcrun --sdk macosx swiftc -O \
  -parse-as-library -swift-version 5 -sdk "$SDK" \
  -target "${ARCH}-apple-macosx14.0" -module-cache-path "$WORK/module-cache" \
  -module-name AmoreChatNativeContextSelfCheck \
  "$ROOT/AmoreChat/Core/ContextCompactor.swift" \
  "$ROOT/AmoreChat/Core/ContextCompactionState.swift" \
  "$ROOT/AmoreChat/Core/ChatModels.swift" \
  "$ROOT/AmoreChat/Core/WebSource.swift" \
  "$ROOT/AmoreChat/Core/ChatArchive.swift" \
  "$ROOT/AmoreChat/Core/ChatArchiveSnapshot.swift" \
  "$ROOT/AmoreChat/Core/LocalDocumentImport.swift" \
  "$ROOT/AmoreChat/Core/DeepSeekImport.swift" \
  "$ROOT/AmoreChat/Core/DeepSeekImportZIP.swift" \
  "$ROOT/AmoreChat/Core/DeepSeekImportResources.swift" \
  "$ROOT/scripts/native_context_selfcheck.swift" -o "$WORK/native-context-selfcheck"
"$WORK/native-context-selfcheck"

# Native user-bubble paging; this is not a SwiftUI geometry screenshot test.
xcrun --sdk macosx swiftc -O -D USER_BUBBLE_SYNTHETIC \
  -parse-as-library -swift-version 5 -sdk "$SDK" \
  -target "${ARCH}-apple-macosx14.0" -module-cache-path "$WORK/module-cache" \
  "$ROOT/AmoreChat/UI/VisibleMessageWindow.swift" \
  "$ROOT/AmoreChat/UI/UserMessageBubblePaging.swift" \
  "$ROOT/Tests/UserMessageBubbleSynthetic.swift" -o "$WORK/native-bubble-selfcheck"
"$WORK/native-bubble-selfcheck"

# Production failure classification and no-output-only authorization recovery.
xcrun --sdk macosx swiftc -O \
  -parse-as-library -swift-version 5 -sdk "$SDK" \
  -target "${ARCH}-apple-macosx14.0" -module-cache-path "$WORK/module-cache" \
  "$ROOT/AmoreChat/Core/ChatModels.swift" \
  "$ROOT/AmoreChat/Core/WebSource.swift" \
  "$ROOT/AmoreChat/Core/ContextCompactionState.swift" \
  "$ROOT/AmoreChat/Core/ChatHTTPFailurePolicy.swift" \
  "$ROOT/AmoreChat/Core/ServerChatAuthorization.swift" \
  "$ROOT/scripts/native_chat_auth_selfcheck.swift" -o "$WORK/native-chat-auth-selfcheck"
"$WORK/native-chat-auth-selfcheck"

# Background refresh policies and public-only cache schema, no UIKit or network.
xcrun --sdk macosx swiftc -O \
  -parse-as-library -swift-version 5 -sdk "$SDK" \
  -target "${ARCH}-apple-macosx14.0" -module-cache-path "$WORK/module-cache" \
  "$ROOT/AmoreChat/Core/BackendPublicConfig.swift" \
  "$ROOT/AmoreChat/Core/BackgroundRefreshPolicy.swift" \
  "$ROOT/scripts/native_background_refresh_selfcheck.swift" -o "$WORK/native-background-refresh-selfcheck"
"$WORK/native-background-refresh-selfcheck"
