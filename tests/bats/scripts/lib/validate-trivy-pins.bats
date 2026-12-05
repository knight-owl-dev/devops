#!/usr/bin/env bats
# shellcheck shell=bash
#
# Tests for scripts/lib/validate-trivy-pins.sh — the gate that keeps the Trivy
# scanner version equal across the Makefile and every site that installs it:
# the CVE monitor workflow and the build-verify-scan composite action. Each
# test builds a minimal fake repo under BATS_TEST_TMPDIR holding a Makefile and
# both sites, then runs the script against it.
#
# REPO_ROOT inside the script is derived from its own path, so we symlink the
# real scripts/lib into the fake repo.

load ../../helpers/common

setup() {
  common_setup
  FAKE_REPO="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${FAKE_REPO}/scripts" "${FAKE_REPO}/.github/workflows" \
    "${FAKE_REPO}/.github/actions/build-verify-scan"
  ln -s "${REPO_ROOT}/scripts/lib" "${FAKE_REPO}/scripts/lib"
  SCRIPT="${FAKE_REPO}/scripts/lib/validate-trivy-pins.sh"
  export SCRIPT FAKE_REPO
}

_make_makefile() { printf 'TRIVY_IMAGE := aquasec/trivy:%s\n' "$1" > "${FAKE_REPO}/Makefile"; }

# _make_workflow <name> [version] — an empty version omits the `version:` input.
_make_workflow() {
  local name="$1" version="${2-}"
  {
    echo "jobs:"
    echo "  scan:"
    echo "    steps:"
    echo "      - uses: aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25"
    echo "        with:"
    echo "          image-ref: example:latest"
    if [[ -n "${version}" ]]; then
      echo "          version: ${version}"
    fi
  } > "${FAKE_REPO}/.github/workflows/${name}.yml"
}

# _make_split_workflow <name> <version> [setup] [skip] — Trivy installed by a
# setup-trivy step and trivy-action skipping its own setup. setup places the
# setup-trivy step: before (default), after, other-job, or none. skip is the
# skip-setup-trivy value (default true). An empty version omits `version:`. A
# job with no Trivy step rides along.
_make_split_workflow() {
  local name="$1" version="$2" setup="${3:-before}" skip="${4:-true}"
  _setup_step() {
    echo "      - uses: aquasecurity/setup-trivy@81e514348e19b6112ce2a7e3ecbafe19c1e1f567"
    if [[ -n "${version}" ]]; then
      echo "        with:"
      echo "          version: ${version}"
    fi
  }
  {
    echo "jobs:"
    echo "  matrix:"
    echo "    steps:"
    echo "      - run: echo hi"
    if [[ "${setup}" == other-job ]]; then
      _setup_step
    fi
    echo "  build:"
    echo "    steps:"
    if [[ "${setup}" == before ]]; then
      _setup_step
    fi
    echo "      - uses: aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25"
    echo "        with:"
    echo "          image-ref: example:latest"
    echo "          skip-setup-trivy: ${skip}"
    if [[ "${setup}" == after ]]; then
      _setup_step
    fi
  } > "${FAKE_REPO}/.github/workflows/${name}.yml"
}

# _make_action [version] [setup] [skip] — the composite action: setup-trivy
# carrying the pin, then trivy-action skipping its own setup. setup places the
# setup-trivy step: before (default), after, or none. An empty version omits
# `version:`.
_make_action() {
  local version="${1-}" setup="${2:-before}" skip="${3:-true}"
  _setup_step() {
    echo "    - uses: aquasecurity/setup-trivy@81e514348e19b6112ce2a7e3ecbafe19c1e1f567"
    if [[ -n "${version}" ]]; then
      echo "      with:"
      echo "        version: ${version}"
    fi
  }
  {
    echo "runs:"
    echo "  using: composite"
    echo "  steps:"
    echo "    - run: echo build"
    echo "      shell: bash"
    if [[ "${setup}" == before ]]; then
      _setup_step
    fi
    echo "    - uses: aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25"
    echo "      with:"
    echo "        image-ref: example:verify"
    echo "        skip-setup-trivy: ${skip}"
    if [[ "${setup}" == after ]]; then
      _setup_step
    fi
  } > "${FAKE_REPO}/.github/actions/build-verify-scan/action.yml"
}

# Both sites pinned identically unless a test overrides one.
_make_sites() {
  _make_workflow cve-monitor "$1"
  _make_action "$1"
}

# ── happy path ───────────────────────────────────────────────────────

@test "exits 0 when the Makefile and both sites pin the same version" {
  _make_makefile "0.73.0"
  _make_sites "v0.73.0"
  run "${SCRIPT}"
  assert_success
  assert_output ""
}

# ── drift ────────────────────────────────────────────────────────────

@test "exits 1 and names both versions when the workflow drifts from the Makefile" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor "v0.70.0"
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: pinned to 'v0.70.0', Makefile pins '0.73.0'"
}

@test "exits 1 when the action's setup-trivy pin drifts from the Makefile" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor "v0.73.0"
  _make_action "v0.70.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "build-verify-scan/action.yml: pinned to 'v0.70.0', Makefile pins '0.73.0'"
}

@test "reports every drifted site, not just the first" {
  _make_makefile "0.73.0"
  _make_sites "v0.70.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: pinned to 'v0.70.0'"
  assert_output --partial "action.yml: pinned to 'v0.70.0'"
}

# ── prefix rules ─────────────────────────────────────────────────────

@test "exits 1 when a pin lacks the v prefix" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor "0.73.0"
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: release tag must be v-prefixed"
}

@test "exits 1 when the Makefile Docker tag carries a v prefix" {
  _make_makefile "v0.73.0"
  _make_sites "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "Makefile: Docker tag must be bare"
}

# ── missing pins ─────────────────────────────────────────────────────

@test "exits 1 when a trivy-action step omits version, which would use the action default" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor ""
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: trivy-action step has no 'version:'"
}

@test "exits 1 when a site has no trivy-action step at all" {
  _make_makefile "0.73.0"
  _make_action "v0.73.0"
  printf 'jobs:\n  scan:\n    steps:\n      - run: echo hi\n' \
    > "${FAKE_REPO}/.github/workflows/cve-monitor.yml"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: no aquasecurity/trivy-action step found"
}

@test "exits 1 when the Makefile has no trivy image pin" {
  printf 'all:\n\t@echo hi\n' > "${FAKE_REPO}/Makefile"
  _make_sites "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "Makefile: no aquasec/trivy:<version> pin found"
}

@test "exits 1 when the workflow is missing" {
  _make_makefile "0.73.0"
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: not found"
}

@test "exits 1 when the action is missing" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "build-verify-scan/action.yml: not found"
}

# ── setup-trivy installs ─────────────────────────────────────────────

@test "exits 0 when setup-trivy carries the pin and trivy-action skips setup" {
  _make_makefile "0.73.0"
  _make_split_workflow cve-monitor "v0.73.0"
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_success
  assert_output ""
}

@test "exits 1 when a setup-trivy step omits version" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor "v0.73.0"
  _make_action ""
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "action.yml: setup-trivy step has no 'version:'"
}

@test "exits 1 when trivy-action skips setup with no setup-trivy step in its job" {
  _make_makefile "0.73.0"
  _make_split_workflow cve-monitor "v0.73.0" none
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: trivy-action step skips setup, but no setup-trivy step precedes it"
}

@test "exits 1 when the action's trivy-action skips setup with none before it" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor "v0.73.0"
  _make_action "v0.73.0" none
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "action.yml: trivy-action step skips setup, but no setup-trivy step precedes it"
}

@test "exits 1 when the setup-trivy step follows the trivy-action step" {
  _make_makefile "0.73.0"
  _make_workflow cve-monitor "v0.73.0"
  _make_action "v0.73.0" after
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "action.yml: trivy-action step skips setup, but no setup-trivy step precedes it"
}

@test "exits 1 when the setup-trivy step sits in another job" {
  _make_makefile "0.73.0"
  _make_split_workflow cve-monitor "v0.73.0" other-job
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: trivy-action step skips setup, but no setup-trivy step precedes it"
}

@test "treats any skip-setup-trivy value but false as a skip, as trivy-action does" {
  _make_makefile "0.73.0"
  _make_split_workflow cve-monitor "v0.73.0" none '"True"'
  _make_action "v0.73.0"
  run "${SCRIPT}"
  assert_failure 1
  assert_output --partial "cve-monitor.yml: trivy-action step skips setup, but no setup-trivy step precedes it"
}
