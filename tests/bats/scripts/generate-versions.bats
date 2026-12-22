#!/usr/bin/env bats
# shellcheck shell=bash
#
# Tests for scripts/generate-versions.sh, run from a fake repo of
# images/<name>/{version,distributable} fixtures under BATS_TEST_TMPDIR.

load ../helpers/common

setup() {
  common_setup
  SCRIPT="${REPO_ROOT}/scripts/generate-versions.sh"
  FAKE_REPO="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${FAKE_REPO}/images"
  export SCRIPT FAKE_REPO
}

# _seed_image <name> [version] [distributable]
_seed_image() {
  local name="$1" version="${2:-}" dist="${3:-}"
  mkdir -p "${FAKE_REPO}/images/${name}"
  if [[ -n "${version}" ]]; then
    printf '%s\n' "${version}" > "${FAKE_REPO}/images/${name}/version"
  fi
  if [[ -n "${dist}" ]]; then
    touch "${FAKE_REPO}/images/${name}/distributable"
  fi
}

@test "lists each distributable image at its own version" {
  _seed_image ci-tools 1.8.6 dist
  _seed_image other-tool 1.8.7 dist
  cd "${FAKE_REPO}"
  run "${SCRIPT}"
  assert_success
  assert_file_contains artifacts/release/versions.json '^{"ci-tools":"1.8.6","other-tool":"1.8.7"}$'
}

@test "omits non-distributable images" {
  _seed_image ci-tools 1.8.6 dist
  _seed_image node-chromium 1.8.7
  cd "${FAKE_REPO}"
  run "${SCRIPT}"
  assert_success
  assert_file_contains artifacts/release/versions.json '^{"ci-tools":"1.8.6"}$'
}

@test "omits a distributable image not yet released" {
  _seed_image ci-tools 1.8.6 dist
  _seed_image new-tool "" dist
  cd "${FAKE_REPO}"
  run "${SCRIPT}"
  assert_success
  assert_file_contains artifacts/release/versions.json '^{"ci-tools":"1.8.6"}$'
}

@test "writes an empty object when nothing is distributable" {
  _seed_image node-chromium 1.8.7
  cd "${FAKE_REPO}"
  run "${SCRIPT}"
  assert_success
  assert_file_contains artifacts/release/versions.json '^{}$'
}

@test "writes to the given directory" {
  _seed_image ci-tools 1.8.6 dist
  cd "${FAKE_REPO}"
  run "${SCRIPT}" out
  assert_success
  assert_file_exists out/versions.json
}

@test "fails on an invalid version file" {
  _seed_image ci-tools 1.8 dist
  cd "${FAKE_REPO}"
  run "${SCRIPT}"
  assert_failure
}
