#!/usr/bin/env bash
set -euo pipefail
root="${RUNNER_TEMP:?RUNNER_TEMP is required}/vision-xr-toolchain"
mkdir -p "$root"
archive="$root/flutter.tar.xz"
curl --fail --location --retry 3 --silent --show-error \
  https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.44.1-stable.tar.xz \
  -o "$archive"
echo "287937458126a53284ed112c8c7dbc647bea2d09ab65d46e2d5cf94e901aac69  $archive" | sha256sum --check
tar -xJf "$archive" -C "$root"
rm "$archive"
"$root/flutter/bin/flutter" --version
printf '%s\n' "$root/flutter/bin" >> "${GITHUB_PATH:?}"
printf 'FLUTTER_ROOT=%s\n' "$root/flutter" >> "${GITHUB_ENV:?}"
