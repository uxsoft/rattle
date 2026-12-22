# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Modified by rattleup: this file replaces bazel/antt_src.bzl in rattleup's toolchain packages.

"""antt as a repository: the prebuilt bin/antt of a rattleup toolchain package.

Upstream's rule builds antt's crates with rules_rust, which downloads a Rust toolchain and crates.io.
A package ships the antt that its compiler was bootstrapped with, at <package>/bin/antt, two folders
above this module's root (<package>/share/rattle). Only the target `antt` is provided, which is all that
the rules for Rattle crates run. The compiler's own crates, which link antt's libraries, don't ship.
"""

_BUILD = """genrule(
    name = "antt",
    srcs = ["prebuilt/antt"],
    outs = ["antt.bin"],
    cmd = "cp $< $@",
    executable = True,
    visibility = ["//visibility:public"],
)
"""

def _antt_src_impl(rctx):
    module = rctx.path(Label("//:MODULE.bazel")).realpath.dirname
    antt = module.dirname.dirname.get_child("bin").get_child("antt")
    rctx.watch(antt)
    if not antt.exists:
        fail("%s is missing: this module is meant to sit at <package>/share/rattle in a rattleup toolchain" % antt)
    rctx.symlink(antt, "prebuilt/antt")
    rctx.file("BUILD.bazel", _BUILD, executable = False)

antt_src = repository_rule(implementation = _antt_src_impl, local = True)
