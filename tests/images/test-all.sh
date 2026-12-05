#!/usr/bin/env bash
set -euo pipefail

#
# The PR image gate, locally: build, scan and verify each buildable image the
# way CI's image legs do, and report every failure.
#
# Builds the host's arch only; CI covers the other. Reading publish's registry
# build cache predicts CI, stale distro layers included. NO_CACHE=1 builds
# fresh instead, which answers whether a cache bust would clear a finding.
#
# Usage:
#   ./tests/images/test-all.sh               # every buildable image
#   IMAGE=<name> ./tests/images/test-all.sh  # scope to one
#   NO_CACHE=1 ./tests/images/test-all.sh    # build without cache
#
# Requirements:
#   - Docker with buildx, and the containerd image store for the cache import
#   - `docker login ghcr.io` while an image's package is private (every new
#     one starts so); without it the import falls back to fresh layers
#
# Exit codes:
#   0 - Every image built, scanned clean and verified
#   1 - A build, scan or verify failed, or IMAGE is not buildable
#

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

# shellcheck source=scripts/lib/images.sh
source "${REPO_ROOT}/scripts/lib/images.sh"

cd "${REPO_ROOT}"

# Capture then split — a here-string of "" would yield one empty element.
discovered="$(buildable_images)"
images=()
if [[ -n "${discovered}" ]]; then
  mapfile -t images <<< "${discovered}"
fi

if [[ -n "${IMAGE:-}" ]]; then
  if [[ ! " ${images[*]} " == *" ${IMAGE} "* ]]; then
    echo "ERROR: ${IMAGE} is not a buildable image (no images/${IMAGE}/Dockerfile)" >&2
    exit 1
  fi
  images=("${IMAGE}")
fi

arch="$(docker version --format '{{.Server.Arch}}')"

# build <image> — the action's build, for the host's arch, tagged <image>:local.
build() {
  local image="$1"
  local lines line
  local args=()

  # Called under `if !`, which suspends errexit: fail explicitly.
  if [[ ! -r "images/${image}/versions.lock" ]]; then
    echo "ERROR: images/${image}/versions.lock unreadable" >&2
    return 1
  fi
  lines="$(cat "images/${image}/versions.lock")"
  while IFS= read -r line; do
    [[ -n "${line}" ]] && args+=(--build-arg "${line}")
  done <<< "${lines}"

  if [[ -n "${NO_CACHE:-}" ]]; then
    args+=(--no-cache)
  else
    args+=(--cache-from "type=registry,ref=ghcr.io/knight-owl-dev/${image}:buildcache-${arch}")
  fi

  docker buildx build \
    --platform "linux/${arch}" \
    --load \
    --tag "${image}:local" \
    --build-context shared=scripts/build \
    "${args[@]}" \
    "images/${image}/"
}

failed=()
for image in "${images[@]}"; do
  echo "==> ${image} (linux/${arch}${NO_CACHE:+, no cache})"
  if ! build "${image}"; then
    failed+=("${image}:build")
    continue
  fi
  make --no-print-directory scan-only IMAGE="${image}" || failed+=("${image}:scan")
  make --no-print-directory verify IMAGE="${image}" || failed+=("${image}:verify")
done

if [[ ${#failed[@]} -gt 0 ]]; then
  echo "FAILED: ${failed[*]}" >&2
  exit 1
fi
echo "OK: ${images[*]} (linux/${arch})"
