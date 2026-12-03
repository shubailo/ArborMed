#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
commit="$(git -C "$root" rev-parse --verify HEAD)"
[[ "$commit" =~ ^[0-9a-f]{40}$ ]]

verify_checkout() {
  local current changes
  current="$(git -C "$root" rev-parse --verify HEAD)"
  changes="$(git -C "$root" status --porcelain=v1 --untracked-files=all --ignore-submodules=none -- . "$@")"
  if [[ "$current" != "$commit" || -n "$changes" ]]; then
    printf 'Build the web release from a clean checkout of %s.\n%s\n' "$commit" "$changes" >&2
    return 1
  fi
}

verify_checkout
sdk="${FLUTTER_ROOT:-${TMPDIR:-/tmp}/arbormed-flutter-3.38.9}"
if [[ ! -x "$sdk/bin/flutter" ]]; then
  git clone --quiet --depth 1 --branch 3.38.9 https://github.com/flutter/flutter.git "$sdk"
fi
export PATH="$(cd "$sdk/bin" && pwd):$PATH"
cd "$root/apps/student_app"
rm -f -- build/web/release.json
export FLUTTER_SUPPRESS_ANALYTICS=true
flutter pub get --enforce-lockfile
if [[ "${1:-}" == "--check" ]]; then
  flutter analyze
  flutter test
fi
defines=()
for key in API_URL WEB_FIREBASE_API_KEY WEB_FIREBASE_APP_ID FIREBASE_MESSAGING_SENDER_ID FIREBASE_PROJECT_ID WEB_FIREBASE_AUTH_DOMAIN FIREBASE_STORAGE_BUCKET WEB_FIREBASE_MEASUREMENT_ID; do
  if [[ -n "${!key:-}" ]]; then defines+=("--dart-define=$key=${!key}"); fi
done
flutter build web --release "${defines[@]}"
test -s build/web/main.dart.js
test -s build/web/sqlite3.wasm
if [[ "${1:-}" == "--check" ]]; then
  flutter build web --release --no-web-resources-cdn \
    --target=test/browser/quiz_progress_probe.dart --output=build/quiz_probe
  ARBORMED_QUIZ_PROBE="$PWD/build/quiz_probe" node --test "$root/scripts/test_web_quiz_queue.cjs"
fi

# Flutter can regenerate desktop plugin registrations while preparing the web build.
verify_checkout ':(exclude)apps/student_app/linux/flutter/generated_*' \
  ':(exclude)apps/student_app/macos/Flutter/GeneratedPluginRegistrant.swift' \
  ':(exclude)apps/student_app/windows/flutter/generated_*'
printf '{"commit":"%s"}\n' "$commit" > build/web/release.json
