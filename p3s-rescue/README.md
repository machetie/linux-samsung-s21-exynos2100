# p3s-rescue Build & Tooling Guide

## Out-of-Tree (OOT) Kernel Module Builds (`#137`, `#149`)

**Worker / Developer Rule:** **Always use `p3s-rescue/scripts/p3s-oot-module-build.sh` for out-of-tree kernel module builds. Raw `make -C <kbuild> M=<extmod>` invocations with unsafe `M` directories are refused by `p3s-make-guard`.**

### Why raw `make -C <kbuild> M=<extmod>` is dangerous

In Linux 7.3 Kbuild (`Makefile:195`, `Makefile:687-730`), running raw `make -C <kbuild> M=<extmod>` when `KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT` or `M == O` overwrites `<extmod>/Makefile` with an auto-generated Kbuild wrapper (`export KBUILD_EXTMOD_OUTPUT = <extmod>`) and creates a self-referential `source -> .` symlink. Subsequent `make` invocations enter an unbounded `scripts/Makefile.build obj=.` recursion (fork bomb).

### Safe OOT Module Build Command

```sh
p3s-rescue/scripts/p3s-oot-module-build.sh -O /tmp/p3s-out/kbuild -M /tmp/p3s-oot-mod-<name> <module-src-dir> modules
```

`p3s-oot-module-build.sh` validates separate `<kbuild>` (`-O`) and `<mod-out>` (`-M`) paths outside the repository tree, rejects `source` symlinks and generated Kbuild wrapper Makefiles, stages sources cleanly, and invokes `make`.

### Enabling the PATH-Level `make` Guard (`p3s-make-guard`)

Prepend `p3s-rescue/scripts/make-guard-bin` to `PATH` in worker/agent sessions (e.g., `~/.bashrc`, `~/.profile`, systemd environment, or session wrapper):

```sh
export PATH="/home/user/github_repos/linux-samsung-s21-exynos2100/p3s-rescue/scripts/make-guard-bin:${PATH}"
```

Or query the directory dynamically:

```sh
export PATH="$(p3s-rescue/scripts/p3s-make-guard --shim-dir):${PATH}"
```

Alternatively, symlink directly into a user bin directory ahead of `/usr/bin`:

```sh
ln -sf /home/user/github_repos/linux-samsung-s21-exynos2100/p3s-rescue/scripts/p3s-make-guard ~/.local/bin/make
```

When placed first in `PATH`:
- Intercepts `make` calls carrying **both** `-C <dir>` (or `--directory`) **and** `M=<dir>`.
- Refuses (`exit 1`, short error pointing to `p3s-oot-module-build.sh`) before spawning real `make` if:
  1. `<M>/source` is a symlink pointing into `<M>` (e.g. `source -> .`),
  2. `<M>` equals or overlaps `-C` / `O=` / `KBUILD_OUTPUT` build output dir, or
  3. `KBUILD_EXTMOD == KBUILD_EXTMOD_OUTPUT` would result (`MO == M`, `<M>/Makefile` contains a `KBUILD_EXTMOD_OUTPUT` wrapper, or `-C` is a Kbuild output wrapper dir without a separate `MO=`).
- Passes all other `make` calls (normal in-tree kernel builds, `make` without `-C`+`M=`, Kbuild internal sub-makes, and safe OOT builds) directly through to the underlying `make` binary.

### Regression Tests

```sh
p3s-rescue/scripts/test-make-guard.sh
p3s-rescue/scripts/test-oot-module-build.sh
```
