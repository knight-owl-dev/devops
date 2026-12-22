#!/usr/bin/env bats
# shellcheck shell=bash
#
# Unit tests for scripts/lib/json.sh.

load ../../helpers/common

setup() {
  common_setup
  LIB="${REPO_ROOT}/scripts/lib/json.sh"
  export LIB
}

@test "json_array renders an empty array for no arguments" {
  # shellcheck disable=SC1090
  source "${LIB}"
  run json_array
  assert_success
  assert_output "[]"
}

@test "json_array renders a single element" {
  # shellcheck disable=SC1090
  source "${LIB}"
  run json_array ci-tools
  assert_success
  assert_output '["ci-tools"]'
}

@test "json_array renders multiple elements" {
  # shellcheck disable=SC1090
  source "${LIB}"
  run json_array ci-tools docs
  assert_success
  assert_output '["ci-tools","docs"]'
}

@test "json_object renders an empty object for no arguments" {
  # shellcheck disable=SC1090
  source "${LIB}"
  run json_object
  assert_success
  assert_output "{}"
}

@test "json_object renders key/value pairs" {
  # shellcheck disable=SC1090
  source "${LIB}"
  run json_object ci-tools 1.8.6 docs 1.8.7
  assert_success
  assert_output '{"ci-tools":"1.8.6","docs":"1.8.7"}'
}

@test "json_object rejects an odd argument count" {
  # shellcheck disable=SC1090
  source "${LIB}"
  run json_object ci-tools
  assert_failure
  assert_output --partial "key/value pairs"
}
