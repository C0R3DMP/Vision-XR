#!/usr/bin/env bash
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
ci_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="${RUNNER_TEMP:?}/vision-xr-flutter-tests"
mkdir -p "$tmp"
base="$tmp/r17"
git -C "$root" fetch --no-tags --depth=1 https://github.com/C0R3DMP/Vision-XR.git 7021b4dd3469c15d3f7c4568040dc06e103bf9ab
git -C "$root" worktree add --detach "$base" FETCH_HEAD
test "$(git -C "$base" rev-parse HEAD)" = 7021b4dd3469c15d3f7c4568040dc06e103bf9ab
trap 'git -C "$root" worktree remove --force "$base"' EXIT
run_tests() {
  local directory="$1" output="$2" status=0
  (
    cd "$directory"
    flutter pub get --enforce-lockfile
    git diff --exit-code -- pubspec.lock
  )
  (cd "$directory"; flutter test --machine > "$output") || status=$?
  # Exit 1 is conventional for test failures. The JSON gate validates every failure.
  if ((status > 1)); then return "$status"; fi
}
run_tests "$base" "$tmp/r17.jsonl"
cd "$root"
flutter pub get --enforce-lockfile
git diff --exit-code -- pubspec.lock
# A fresh checkout needs package configs for every retained package that
# root analysis covers, including the detached assistant reference package.
# These packages have no tracked lockfiles; do not modify root dependencies.
for package in packages/orion_glass packages/orion_assistant; do
  (cd "$package"; flutter pub get)
done
git diff --exit-code -- pubspec.lock
flutter analyze
run_tests "$root" "$tmp/current.jsonl"
python3 "$ci_dir/compare_flutter_results.py" "$tmp/r17.jsonl" "$tmp/current.jsonl"
