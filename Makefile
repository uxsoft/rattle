# Thin wrappers over tools/toolchain.sh and Bazel. Each runs under mise, so no shell activation is needed.
MISE := mise exec --

.PHONY: toolchain build run test fmt dist dist-test dist-publish dist-spool e2e

toolchain:
	tools/toolchain.sh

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
# temporary HOME from a temporary dist root, updates it and uninstalls it (dist/test-init.sh).
e2e: dist-spool
	dist/test-init.sh
