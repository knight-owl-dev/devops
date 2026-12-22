#!/usr/bin/env bash
set -euo pipefail

#
# Write versions.json: each released distributable image's version, which is
# the tag of the release carrying its assets. A release ships assets only for
# images it rebuilt, so downstream repos (apt, homebrew-tap) resolve an image's
# latest assets through this file, not through the latest release's assets.
#
# Assumes the current working directory is the repo root.
#
# Usage:
#   ./scripts/generate-versions.sh [out-dir]   # default: artifacts/release
#
# Exit codes:
#   0 - versions.json written
#   1 - An image has an invalid version file
#

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=scripts/lib/version.sh
source "${SCRIPT_DIR}/lib/version.sh"
# shellcheck source=scripts/lib/json.sh
source "${SCRIPT_DIR}/lib/json.sh"
# shellcheck source=scripts/lib/images.sh
source "${SCRIPT_DIR}/lib/images.sh"

OUT_DIR="${1:-artifacts/release}"

discovered="$(distributable_images)"
names=()
if [[ -n "${discovered}" ]]; then
  mapfile -t names <<< "${discovered}"
fi

pairs=()
for name in "${names[@]}"; do
  # Not yet released: no version, no assets anywhere.
  [[ -f "images/${name}/version" ]] || continue
  version="$(read_image_version "${name}")"
  pairs+=("${name}" "${version}")
done

if [[ ${#pairs[@]} -gt 0 ]]; then
  json="$(json_object "${pairs[@]}")"
else
  json="{}"
fi

mkdir -p "${OUT_DIR}"
echo "${json}" > "${OUT_DIR}/versions.json"
echo "${OUT_DIR}/versions.json: ${json}"
