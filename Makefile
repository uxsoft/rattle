# Thin wrappers over tools/toolchain.sh and Bazel. Each runs under mise, so no shell activation is needed.
MISE := mise exec --

.PHONY: toolchain std-tree std-test build run test fmt dist dist-test dist-publish dist-spool e2e coil-e2e dist-e2e \
	compiler-upload compiler-fetch release-build

toolchain:
	tools/toolchain.sh

# Makes .toolchain/rattle-std again, the module root that MODULE.bazel uses: upstream's checkout with our fork of
# the library from std/ (std/FORK.md). make toolchain does it too; this skips the rest.
std-tree:
	tools/toolchain.sh --std-tree

# The fork's library, proved and tested with nothing taken from a release (--define checked=off), with the logic
# that std/ vendors: tools/std-test.sh. std/FORK.md has its timings.
std-test:
	tools/std-test.sh

build:
	$(MISE) bazel build //...

run:
	$(MISE) bazel run //crates/spool

test:
	$(MISE) bazel test //...

# Upstream's formatter (rattle/tools/format) rewrites the files in place; it needs full paths.
# xargs keeps paths with spaces whole, and with -r runs nothing when there is no .rt file.
fmt:
	find "$(CURDIR)/crates" -name '*.rt' -print0 | xargs -0 -r $(MISE) bazel run @rattle//tools/format/cli:rattle_format --

# Toolchain packages (dist/README.md): build one for a channel into out/dist/, smoke-test it, publish it.
CHANNEL ?= stable

dist:
	dist/build-package.sh $(CHANNEL)

dist-test:
	dist/test-package.sh

dist-publish:
	@test -n "$(DIR)" || { echo "usage: make dist-publish DIR=<dist root>" >&2; exit 1; }
	dist/publish-local.sh "$(DIR)"

# spool itself (dist/README.md): the static O3 binary, its release manifest and spool-init.sh into out/dist/.
dist-spool:
	dist/build-spool.sh

# The installer's end-to-end test: builds spool as dist-spool does, then installs it with spool-init.sh into a
# temporary HOME from a temporary dist root, updates it and uninstalls it (dist/test-init.sh). Then the same from
# a folder that plays GitHub's releases, filled by the publishing script (dist/test-github.sh). No network.
e2e: dist-spool
	dist/test-init.sh
	dist/test-github.sh

# coil's end-to-end test (crates/coil_e2e): `coil new hello`, then build, run, build --unproved and check it; test,
# fmt and clean on a package with a passing and a failing test; a workspace with path and git dependencies; each key
# of [proofs]; packages that call C, which need a C compiler; and edits and interrupts. coil gets no Bazel. The same target compares coil's plans with upstream's
# Bazel rules, and only that runs Bazel, which keeps the modules that it fetches in COIL_E2E_BAZEL_CACHE.
# It runs against TOOLCHAIN, an unpacked toolchain package (one that `make dist` built, unpacked with
# `tar --zstd -xf out/dist/rattle/*/rattle-*.tar.zst -C <dir>`).
COIL_E2E_BAZEL_CACHE ?= $(HOME)/.cache/spool/coil-e2e-bazel

coil-e2e:
	@test -n "$(TOOLCHAIN)" || { echo "usage: make coil-e2e TOOLCHAIN=<unpacked toolchain package>" >&2; exit 1; }
	$(MISE) bazel build //crates/coil
	$(MISE) bazel test //crates/coil_e2e:coil_e2e_test --test_output=all --nocache_test_results \
		--test_env=COIL_E2E_TOOLCHAIN="$(abspath $(TOOLCHAIN))" \
		--test_env=COIL_E2E_COIL="$(CURDIR)/$$($(MISE) bazel cquery --output=files //crates/coil 2>/dev/null | grep '/coil$$')" \
		--test_env=COIL_E2E_BAZEL_CACHE="$(COIL_E2E_BAZEL_CACHE)" --test_env=COIL_E2E_RECORDINGS \
		--test_env=PATH

# The whole user flow with a real toolchain package (dist/test-e2e.sh): spool-init.sh -y in a temporary HOME,
# then `coil new hello`, `coil build` with no network, `coil run` and `coil test` through spool's proxy, and a build with a
# rattle-toolchain.toml that pins a second installed toolchain. The package, with bin/coil, is cached in
# $SPOOL_STORE/packages/ by what goes into it, so it is built (about 6.5 minutes, never a bootstrap) only when
# coil or the packaging changed.
dist-e2e:
	dist/test-e2e.sh

# The compiler that CI builds releases with (dist/README.md, "The compiler artifact"). compiler-upload publishes the
# one that this machine bootstrapped, bootstrapping it first if needed, and starts the release that waited for it.
# compiler-fetch puts the published one in the store, checked, so that make toolchain needn't bootstrap.
compiler-upload:
	tools/compiler-artifact.sh upload

compiler-fetch:
	tools/compiler-artifact.sh fetch

# Builds and tests what a release of HEAD would publish, into out/dist/, and publishes nothing
# (dist/release-build.sh). The release workflow runs it.
release-build:
	dist/release-build.sh
