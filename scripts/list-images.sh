#!/usr/bin/env bash
set -euo pipefail

#
# List an image set as a JSON array, for a CI matrix.
#
# Sets (see scripts/lib/images.sh):
#   buildable      - every image with a Dockerfile; CI builds, verifies and
#                    scans each on every PR
#   distributable  - images carrying a `distributable` marker; CI builds and
#                    tests their debs on every PR
#
# Unlike compute-build-matrix.sh this ignores release stamps and the registry.
#
# Assumes the current working directory is the repo root.
#
# Emits to ${GITHUB_OUTPUT} when set, else stdout:
#   images=<JSON array of image names>
#
# Usage:
#   ./scripts/list-images.sh <buildable|distributable>
#
# Exit codes:
#   0 - Set listed (possibly empty)
#   1 - Missing or unknown set
#

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=scripts/lib/json.sh
source "${SCRIPT_DIR}/lib/json.sh"
# shellcheck source=scripts/lib/images.sh
source "${SCRIPT_DIR}/lib/images.sh"

usage() {
  echo "Usage: $(basename "$0") <buildable|distributable>" >&2
  exit 1
}

[[ $# -eq 1 ]] || usage

case "$1" in
  buildable) discovered="$(buildable_images)" ;;
  distributable) discovered="$(distributable_images)" ;;
  *) usage ;;
esac

# Split only when non-empty: a here-string of "" yields one empty element.
images=()
if [[ -n "${discovered}" ]]; then
  mapfile -t images <<< "${discovered}"
fi

if [[ ${#images[@]} -gt 0 ]]; then
  images_json="$(json_array "${images[@]}")"
else
  images_json="[]"
fi

echo "images=${images_json}" >> "${GITHUB_OUTPUT:-/dev/stdout}"
