#!/usr/bin/env bats
# shellcheck shell=bash
#
# Tests for scripts/list-images.sh. The script operates on the current working
# directory, so each test builds a fake images/ tree under BATS_TEST_TMPDIR and
# runs the real script from there.

load ../helpers/common

setup() {
  common_setup
  SCRIPT="${REPO_ROOT}/scripts/list-images.sh"
  FAKE_REPO="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${FAKE_REPO}"
  unset GITHUB_OUTPUT
  export SCRIPT FAKE_REPO
}

# _seed_image <name> [marker...] — a Dockerfile plus each named marker file.
_seed_image() {
  local name="$1"
  shift
  mkdir -p "${FAKE_REPO}/images/${name}"
  touch "${FAKE_REPO}/images/${name}/Dockerfile"
  local marker
  for marker in "$@"; do
    touch "${FAKE_REPO}/images/${name}/${marker}"
  done
}

@test "buildable lists every image with a Dockerfile, released or not" {
  _seed_image ci-tools version distributable
  _seed_image docs version
  _seed_image fresh
  cd "${FAKE_REPO}"
  run "${SCRIPT}" buildable
  assert_success
  assert_output 'images=["ci-tools","docs","fresh"]'
}

@test "buildable skips a directory without a Dockerfile" {
  _seed_image docs
  mkdir -p "${FAKE_REPO}/images/stray"
  cd "${FAKE_REPO}"
  run "${SCRIPT}" buildable
  assert_success
  assert_output 'images=["docs"]'
}

@test "distributable lists only images carrying the marker" {
  _seed_image ci-tools distributable
  _seed_image docs
  cd "${FAKE_REPO}"
  run "${SCRIPT}" distributable
  assert_success
  assert_output 'images=["ci-tools"]'
}

@test "distributable lists multiple marked images" {
  _seed_image ci-tools distributable
  _seed_image other distributable
  cd "${FAKE_REPO}"
  run "${SCRIPT}" distributable
  assert_success
  assert_output 'images=["ci-tools","other"]'
}

@test "emits an empty array when the set is empty" {
  _seed_image docs
  cd "${FAKE_REPO}"
  run "${SCRIPT}" distributable
  assert_success
  assert_output "images=[]"
}

@test "writes to GITHUB_OUTPUT when set" {
  _seed_image docs
  cd "${FAKE_REPO}"
  GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/out" run "${SCRIPT}" buildable
  assert_success
  assert_output ""
  run cat "${BATS_TEST_TMPDIR}/out"
  assert_output 'images=["docs"]'
}

@test "exits 1 with usage without a set" {
  cd "${FAKE_REPO}"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "Usage:"
}

@test "exits 1 with usage on an unknown set" {
  cd "${FAKE_REPO}"
  run "${SCRIPT}" versioned
  assert_failure 1
  assert_output --partial "Usage:"
}
