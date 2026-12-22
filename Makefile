# Thin wrappers over tools/toolchain.sh and Bazel. Each runs under mise, so no shell activation is needed.
MISE := mise exec --

.PHONY: toolchain build run test fmt

toolchain:
	tools/toolchain.sh

build:
	$(MISE) bazel build //...

run:
	$(MISE) bazel run //crates/rattleup

test:
	$(MISE) bazel test //...

# Upstream's formatter (rattle/tools/format) rewrites the files in place; it needs full paths.
# xargs keeps paths with spaces whole, and with -r runs nothing when there is no .rt file.
fmt:
	find "$(CURDIR)/crates" -name '*.rt' -print0 | xargs -0 -r $(MISE) bazel run @rattle//tools/format/cli:rattle_format --
