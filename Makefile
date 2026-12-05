.DEFAULT_GOAL := help

IMAGE ?= ci-tools
IMAGE_TAG ?= $(IMAGE):local
# Prefer the container-installed version for consistency with the rest of the
# validation toolchain; fall back to the repo copy on bare metal.
VALIDATE_ACTION_PINS := $(shell \
	command -v validate-action-pins 2>/dev/null \
	|| echo images/ci-tools/bin/validate-action-pins)
# Whether a human is watching. Probed once; both the container TTY and the
# bats formatter key off it.
IS_TTY := $(shell test -t 0 && echo 1)

# Pass `-t` to `docker run` when stdin is a terminal, so TTY-aware tools see a
# real terminal inside the container.
# Override with `DOCKER_TTY=` (empty) or `DOCKER_TTY=-t` (force) as needed.
DOCKER_TTY ?= $(if $(IS_TTY),-t)

# Every container runs under Docker's init, signalling its process group; why
# is at docker_run() in scripts/lib/docker.sh, the scripts' copy of these flags.
DOCKER_RUN ?= docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 $(DOCKER_TTY)

# ci-tools carries the lint and test toolchain, so recipes re-enter it
# regardless of IMAGE — IMAGE selects what a target acts on, never where it
# runs. Deliberately not $(IMAGE_TAG): `IMAGE=docs` would look for these
# tools in the docs image.
TOOLS_IMAGE ?= ci-tools:local

# A runner that re-enters the image needs it built and current; a missing tag
# otherwise sends Docker to a registry for an image that only exists locally,
# and a stale one silently tests the wrong toolchain. A no-op build is ~1s
# once cached, cheaper than the container start it precedes. Bare overrides
# (CI, already inside the image) get no dependency — there is no Docker there.
image_dep = $(if $(filter docker,$(firstword $(1))),tools-image)

# Builds $(TOOLS_IMAGE) specifically. `build` honors IMAGE and would build
# whichever image the caller is acting on.
tools-image:
	@$(MAKE) --no-print-directory build IMAGE=ci-tools

.PHONY: sync resolve build verify scan clean set-version get-version release \
	lint lint-fix lint-lockfile lint-docker lint-sh lint-sh-fmt lint-sh-fmt-fix \
	lint-actions lint-md lint-md-fix lint-js lint-js-fix lint-spell lint-man man test-package test-bats test-images scan-only \
	tools-image help

# Resolve latest versions, build, and verify image
sync: resolve build verify

# Resolve latest versions and checksums
resolve:
	@scripts/$(IMAGE)/resolve.sh $(TOOLS)

# Set an image's release version (images/$(IMAGE)/version)
set-version:
	@scripts/set-image-version.sh $(IMAGE) $(VERSION)

# Print an image's release version (images/$(IMAGE)/version)
get-version:
	@scripts/get-image-version.sh $(IMAGE)

# Open a release PR: stamp images that changed since their last release and
# open "Release vVERSION" (merging it promotes the tag). The version is either
# bumped from the latest release tag (BUMP=patch|minor|major) or set explicitly
# (VERSION=X.Y.Z, which wins if both are given). Pass AUTOMERGE=1 to enable
# auto-merge once checks pass.
release:
	@AUTOMERGE='$(AUTOMERGE)' scripts/release.sh $(if $(VERSION),$(VERSION),$(BUMP))

# Build image locally. NO_CACHE=1 rebuilds every layer: a cached apt layer
# holds distro packages at the version the cache captured, so scanning over one
# reports CVEs a fresh install from the security repo has patched.
ifdef NO_CACHE
BUILD_FLAGS := --no-cache
endif

build:
	@docker compose \
		--env-file images/$(IMAGE)/versions.lock \
		-f images/$(IMAGE)/compose.yaml \
		build $(BUILD_FLAGS)

# Verify all tools in the built image.
#
# The npm directory carries the expected versions for npm-installed tools.
# Mounted only where it exists: a bind mount would otherwise create it on the
# host for images that have none.
NPM_DIR := $(CURDIR)/images/$(IMAGE)/npm
NPM_MOUNT := $(if $(wildcard $(NPM_DIR)),-v "$(NPM_DIR):/npm:ro",)

# An image that cannot verify itself from inside ships verify-host.sh, and that
# script owns the container lifecycle. Presence is the signal, as with
# NPM_MOUNT above.
HOST_VERIFY := $(wildcard scripts/$(IMAGE)/verify-host.sh)

# An image's verify runs under its strictest consumer's container flags.
# ci-tools: Keystone's lint service (knight-owl-dev/keystone
# scripts/lint/docker-compose.yaml).
VERIFY_FLAGS_ci-tools := --user 12345:12345 --read-only --tmpfs /tmp \
	--cap-drop ALL --security-opt no-new-privileges:true -e HOME=/tmp

verify:
ifneq ($(HOST_VERIFY),)
	@IMAGE="$(IMAGE)" IMAGE_TAG="$(IMAGE_TAG)" $(HOST_VERIFY)
else
	@$(DOCKER_RUN) $(VERIFY_FLAGS_$(IMAGE)) \
		-v "$(CURDIR)/scripts:/scripts:ro" \
		-v "$(CURDIR)/images/$(IMAGE)/versions.lock:/versions.lock:ro" \
		$(NPM_MOUNT) \
		$(IMAGE_TAG) /scripts/$(IMAGE)/verify.sh
endif

# Scan image for vulnerabilities. Policy lives in trivy.yaml; only the
# per-image suppression file is passed here. NO_IGNORE=1 reports what
# .trivyignore.yaml hides, overriding trivy.yaml's exit code so the report
# doesn't fail the build.
ifdef NO_IGNORE
TRIVY_FLAGS := --ignorefile /dev/null --exit-code 0
else
TRIVY_FLAGS := --ignorefile images/$(IMAGE)/.trivyignore.yaml
endif

# Keep in sync with the workflow pins trivy.yaml lists.
TRIVY_IMAGE := aquasec/trivy:0.77.0

scan: build
	@$(MAKE) --no-print-directory scan-only

# Scan $(IMAGE_TAG) as already built; test-images builds its own. Trivy scans
# with defaults when --config is unreadable, so the policy is asserted first.
scan-only:
	@test -r trivy.yaml || { echo "ERROR: trivy.yaml unreadable — the scan would pass without enforcing policy" >&2; exit 1; }
	@echo "Scanning $(IMAGE_TAG) for vulnerabilities$(if $(NO_IGNORE), (suppressions disabled),)..."
	@$(DOCKER_RUN) \
		-v /var/run/docker.sock:/var/run/docker.sock \
		-v "$(CURDIR):/repo:ro" \
		-w /repo \
		$(TRIVY_IMAGE) image \
		--config trivy.yaml \
		$(TRIVY_FLAGS) \
		$(IMAGE_TAG)

# Run all linters. SKIP='lint-a lint-b' drops targets from the run — bootstraps
# a linter whose tool is not yet in the published image CI runs inside.
LINT_TARGETS := lint-lockfile lint-docker lint-sh lint-sh-fmt lint-actions \
	lint-md lint-js lint-spell lint-man

# The lint targets invoke their tools bare, so the toolchain comes from
# wherever make runs, and host tools drift from the image's — shfmt formats
# differently across minor versions. The aggregate targets therefore re-enter
# the image. CI, already inside it, overrides with `LINT_RUNNER=make`.
#
# GITHUB_TOKEN passes through when the host sets it: validate-action-pins then
# gets GitHub's authenticated rate limit (5,000 req/hr, not 60).
LINT_RUNNER ?= $(DOCKER_RUN) -e GITHUB_TOKEN \
	-v "$(CURDIR):/work" -w /work $(TOOLS_IMAGE) make
LINT_IMAGE_DEP := $(call image_dep,$(LINT_RUNNER))

# The empty default rides through to the inner make, so scoping survives the
# container hop: a command-line assignment beats the target-specific one at
# both boundaries.
lint: IMAGE :=
lint: $(LINT_IMAGE_DEP)
	@$(LINT_RUNNER) IMAGE=$(IMAGE) $(filter-out $(SKIP),$(LINT_TARGETS))

# Fix all auto-fixable lint issues. Containerized alongside lint: a host
# shfmt that formats differently would write what the image then rejects.
lint-fix: $(LINT_IMAGE_DEP)
	@$(LINT_RUNNER) lint-sh-fmt-fix lint-md-fix lint-js-fix

# Validate lockfile keys against Dockerfile ARGs and compose build args.
# Target-specific empty default, as in test-package: it beats the global
# IMAGE=ci-tools so a bare run sweeps, and loses to a command-line IMAGE=<name>.
lint-lockfile: IMAGE :=
lint-lockfile:
	@echo "Validating lockfile..." && scripts/lib/validate-lockfile.sh $(IMAGE) && echo "OK"

# Lint Dockerfiles
lint-docker:
	@echo "Linting Dockerfiles..." && hadolint images/*/Dockerfile && echo "OK"

# Lint shell scripts.
#
# Bats files reference variables bats sets at runtime (output,
# BATS_TEST_DIRNAME, BATS_TEST_TMPDIR, ...) plus helper-exported ones
# that shellcheck can't trace across bats_load_library. SC2154
# ("referenced but not assigned") is suppressed for that directory
# only, not globally.
lint-sh:
	@echo "Linting shell scripts..." \
		&& shellcheck scripts/*.sh scripts/*/*.sh tests/deb/*.sh tests/images/*.sh images/*/bin/* images/*/build/*.sh \
		&& shellcheck -e SC2154 $$(find tests/bats -type f \( -name '*.bash' -o -name '*.bats' \)) \
		&& echo "OK"

# Check shell script formatting
lint-sh-fmt:
	@echo "Checking shell script formatting..." \
		&& shfmt -d -i 2 -ci -bn -sr scripts/ tests/ images/*/build/ \
		&& echo "OK"

# Fix shell script formatting
lint-sh-fmt-fix:
	@echo "Fixing shell script formatting..." \
		&& shfmt -w -i 2 -ci -bn -sr scripts/ tests/ images/*/build/ \
		&& echo "OK"

# Lint GitHub Actions workflows
lint-actions:
	@echo "Linting GitHub Actions..." \
		&& actionlint .github/workflows/*.yml \
		&& echo "OK"
	@echo "Validating GitHub Actions pins..." \
		&& $(VALIDATE_ACTION_PINS) .github/workflows/*.yml .github/actions/*/action.yml \
		&& echo "OK"
	@echo "Validating Trivy version pins..." \
		&& scripts/lib/validate-trivy-pins.sh \
		&& echo "OK"

# Lint Markdown files
lint-md:
	@echo "Linting Markdown..." && markdownlint-cli2 '**/*.md' && echo "OK"

# Fix Markdown files
lint-md-fix:
	@echo "Fixing Markdown..." && markdownlint-cli2 --fix '**/*.md' && echo "OK"

# Lint and check formatting of JavaScript; biome.json owns the rules and scope.
lint-js:
	@echo "Linting JavaScript..." && biome ci && echo "OK"

# Fix JavaScript lint and formatting
lint-js-fix:
	@echo "Fixing JavaScript..." && biome check --write && echo "OK"

# Check spelling. --gitignore reuses .gitignore, so ignore paths live in one place.
lint-spell:
	@echo "Checking spelling..." && cspell --no-progress --gitignore '**/*' && echo "OK"

# Lint man pages
lint-man:
	@echo "Linting man pages..." && mandoc -W warning docs/man/man1/*/*.1 > /dev/null && echo "OK"

# Preview man pages
man:
	@mandoc -a docs/man/man1/*/*.1

# Build and test deb packages locally. Discovers distributable images via their
# marker (like CI); pass IMAGE=<name> to scope to one. The target-specific empty
# default overrides the global IMAGE=ci-tools so a bare `make test-package`
# tests the whole distributable set; a command-line IMAGE=... still wins.
test-package: IMAGE :=
test-package:
	@IMAGE='$(IMAGE)' ./tests/deb/test-all.sh

# The PR image gate, locally; see tests/images/test-all.sh. The empty default
# overrides the global IMAGE, as for test-package.
test-images: IMAGE :=
test-images:
	@IMAGE='$(IMAGE)' NO_CACHE='$(NO_CACHE)' ./tests/images/test-all.sh

# Run BATS tests. BATS_RUNNER defaults to running inside the ci-tools
# container via `docker run`, so `make test-bats` works from a stock
# macOS host without needing bats installed. CI (already inside the
# container) overrides with `BATS_RUNNER=bats` to avoid
# docker-in-docker.
BATS_RUNNER ?= $(DOCKER_RUN) \
	-v "$(CURDIR):/work" -w /work $(TOOLS_IMAGE) bats
BATS_IMAGE_DEP := $(call image_dep,$(BATS_RUNNER))

# bats defaults to TAP whatever it is attached to — its own --help claims
# otherwise, and the terminal check it does run only decorates a formatter
# already set to pretty. Ask for pretty when someone is watching, and leave CI
# on TAP.
BATS_FORMAT := $(if $(IS_TTY),--pretty)

test-bats: $(BATS_IMAGE_DEP)
	@$(BATS_RUNNER) $(BATS_FORMAT) -r tests/bats/

# Remove local image
clean:
	@echo "Removing $(IMAGE_TAG) ..."
	@docker rmi $(IMAGE_TAG) 2>/dev/null || true
	@echo "OK"

# Show all commands
help:
	@echo ""
	@echo "Devops Commands (IMAGE=$(IMAGE)):"
	@echo "  make sync              Resolve*, build, and verify image"
	@echo "  make resolve           Resolve all tools to latest*"
	@echo "  make resolve TOOLS=... Pin specific tools (e.g. shfmt:v3.11.0)*"
	@echo "  make set-version VERSION=1.3.0  Set images/\$$(IMAGE)/version"
	@echo "  make get-version       Print images/\$$(IMAGE)/version"
	@echo "  make release BUMP=patch    Open a release PR, version bumped from latest tag"
	@echo "  make release VERSION=1.3.0 Open a release PR at an explicit version"
	@echo "  make build             Build image locally"
	@echo "  make build NO_CACHE=1  Build without layer cache (fresh distro packages)"
	@echo "  make verify            Verify all tools in the built image"
	@echo "  make scan              Scan image for vulnerabilities"
	@echo "  make scan NO_IGNORE=1  Scan without .trivyignore.yaml suppressions"
	@echo "  make clean             Remove local image"
	@echo "  make lint              Run all linters"
	@echo "  make lint SKIP=...     Run all linters except the named targets"
	@echo "  make lint-actions      Lint GitHub Actions workflows"
	@echo "  make lint-lockfile     Validate lockfile against Dockerfile"
	@echo "  make lint-docker       Lint Dockerfiles"
	@echo "  make lint-fix          Fix all auto-fixable lint issues"
	@echo "  make lint-man          Lint man pages"
	@echo "  make lint-md           Lint Markdown files"
	@echo "  make lint-md-fix       Fix Markdown files"
	@echo "  make lint-js           Lint JavaScript"
	@echo "  make lint-js-fix       Fix JavaScript"
	@echo "  make lint-spell        Check spelling"
	@echo "  make lint-sh           Lint shell scripts"
	@echo "  make lint-sh-fmt       Check shell script formatting"
	@echo "  make lint-sh-fmt-fix   Fix shell script formatting"
	@echo "  make man               Preview man pages"
	@echo "  make test-bats         Run BATS tests inside the ci-tools image"
	@echo "  make test-package      Build and test debs for all distributable images"
	@echo "  make test-package IMAGE=foo  Scope deb build/test to one image"
	@echo "  make test-images       Build (as CI does), scan and verify every image"
	@echo "  make test-images NO_CACHE=1  ...built fresh, to test a cache bust"
	@echo "  make help              Show this message"
	@echo ""
	@echo "  * Writes images/\$$(IMAGE)/versions.lock"
	@echo ""
