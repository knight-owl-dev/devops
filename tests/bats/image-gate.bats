#!/usr/bin/env bats
# shellcheck shell=bash
#
# The image gate lives in .github/actions/build-verify-scan, which also pushes
# for publish. A workflow that drops or conditions out its call still lints
# clean, and a push ahead of the scan would ship bytes nothing scanned.

load helpers/common

setup() {
  common_setup
  ACTION="${REPO_ROOT}/.github/actions/build-verify-scan/action.yml"
  export ACTION
}

# _gate_push <workflow> <job> — the push input of each gate step in the job that
# can fail it, one per line ("false" when unset). A condition or
# continue-on-error on the step, or continue-on-error on its job, makes the gate
# advisory, so such a step does not count. Each test pins the job's own `if:`.

# _job_if <workflow> <job> — the job's `if:`.
_job_if() {
  yq -r ".jobs.$2.if" "${REPO_ROOT}/.github/workflows/$1"
}
_gate_push() {
  yq -r ".jobs.$2 | select((.[\"continue-on-error\"] // false) == false)
    | .steps[]
    | select(.uses == \"./.github/actions/build-verify-scan\")
    | select((has(\"if\") | not) and (.[\"continue-on-error\"] // false) == false)
    | .with.push // \"false\"" "${REPO_ROOT}/.github/workflows/$1"
}

# _step_index <selector> — the index of the action step matching a yq select().
_step_index() {
  yq -r ".runs.steps | to_entries | .[] | select($1) | .key" "${ACTION}"
}

@test "CI's image job runs the gate unconditionally, without pushing" {
  run _gate_push ci.yml image
  assert_success
  assert_output "false"
  run _job_if ci.yml image
  assert_output "\${{ needs.discover.outputs.buildable != '[]' }}"
}

@test "publish's build job runs the gate unconditionally, pushing" {
  run _gate_push publish.yml build
  assert_success
  assert_output "true"
  run _job_if publish.yml build
  assert_output "\${{ needs.matrix.outputs.images != '[]' }}"
}

@test "the action pushes only on its push input, after the scan" {
  run _step_index '.value.uses // "" | test("^aquasecurity/trivy-action@")'
  assert_success
  assert_output --regexp '^[0-9]+$'
  local scan="${output}"

  run _step_index '.value.with.outputs // "" | test("push=true")'
  assert_success
  assert_output --regexp '^[0-9]+$'
  local push="${output}"

  [[ "${scan}" -lt "${push}" ]]
  run yq -r ".runs.steps[${push}].if" "${ACTION}"
  assert_output "\${{ inputs.push == 'true' }}"
}

@test "no step before the scan writes to the registry" {
  run _step_index '.value.uses // "" | test("^aquasecurity/trivy-action@")'
  assert_success
  local scan="${output}"

  # A pushed image or an exported cache before the scan leaves layers no scan
  # saw reachable from the public package.
  run yq -r ".runs.steps[:${scan}][]
    | select(((.with.push // \"false\") | tostring | downcase) == \"true\"
      or (.with // {} | has(\"cache-to\"))
      or (.with.outputs // \"\" | test(\"push=true\"))
      or (.run // \"\" | test(\"docker( buildx)? push|--push\")))
    | .name" "${ACTION}"
  assert_success
  assert_output ""
}
