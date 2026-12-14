# Building bcd on the phone, inside Henge: where we are

Handoff notes for the next session. Written 2026-11-28, updated 2026-11-29
(sections 4.9 to 4.12, 5, 6, 7 and 8). Henge build 101.178.

This file describes the attempt to run the whole bcd build (914 steps) on the
iPhone itself, inside the Henge app's own terminal, with no Mac and no VM. It
lists what works, every stand-in and workaround ("shim") made so far, what is
blocked, and what comes next.

The scripts named here are copied next to this file in `docs/bcd-phone-build/`
so they are not lost if the phone's Shared folder is cleared.

---

## 1. The short version

- Steps **246 to 265** of the bcd build are **done on the phone**.
  That covers the Wine native tools configure, GMP, nettle, GnuTLS, FFmpeg,
  MoltenVK v1.4.2 and Mesa 25.0.7.
- MoltenVK and Mesa were **built and staged, but not run yet**.
- Step 266 is not needed. Steps **267 to 269** are three small checks that have
  **not been run** (the command was refused twice by the permission system; it
  was not worked around; the user has to say "run").
- Step **271 (KosmicKrisp)** is the next big one and needs a hand-made route
  (section 8). Ask the user before starting it.
- The build tools m4, flex, bison and pkgconf work, in `Toolchain/opt/<name>`.

---

## 2. Places

The app's folder name changes when Henge is reinstalled. Find it again rather
than trusting the long number. In this file:

    C = /var/mobile/Containers/Data/Application/<app id>/Documents
    T = $C/Projects/Toolchain          (same as $HENGE_TOOLS; never override it)

| Place | What it is |
|---|---|
| `$C/Projects/Henge-source` | Henge's own source. This repo folder. |
| `$C/Projects/bcd-fork` | The bcd source tree being built. |
| `$C/Projects/Toolchain` | The on-phone compiler kit (T). |
| `$C/Projects/BCD-Toolkit/b2` | Work folder for the m4/flex/bison build. |
| `$C/toolchains` | Big third-party sources: `MoltenVK`, `MoltenVK-build`, `MoltenVK-cpm-cache`, `mesa-25.0.7`, `mesa-pytools`. |
| `$C/Shared` | Scripts, logs and IPAs. Visible in the Files app. |

Inside `T`:

| Folder | Contents |
|---|---|
| `bin` | clang, clang++, ar, ninja, cmake, python3, plus `devtools.names` / `devtools.py` (see 4.1) |
| `bin-next` | `gnumake`, `nbash`, `install`, `mktemp`, and older shells (`pbash`, `bash`, `sh`). Many `nbash.bak-*` backups. `make.off-1128` is a make that crashed Henge: do not use. |
| `opt` | `m4`, `flex`, `bison`, `pkgconf`, `llvm` (only bin + lib; has llvm-ar and llvm-config; **no** `lib/cmake`), `standins` |
| `opt-old` | Earlier builds of the opt tools, kept as backup |
| `sdk` | `iPhoneOS.sdk` (27.0) |
| `include-host`, `stub-include` | Stand-in headers (see 4.6) |
| `share/henge-standins` | `true-signed`, a signed do-nothing program |
| `henge.cmake` | cmake toolchain file; always drives ninja |
| `python` | python 3.15.2 |

Compiler: Apple clang 21.0.0, target arm64-apple-darwin27.

---

## 3. How the bcd build is driven

`Shared/bcd-build` (copied here as `docs/bcd-phone-build/bcd-build-henge`) is a
Python script that walks the bcd build's step list and runs each step with the
phone's limits handled. It is **not the same file** as `tools/ios-kit/bcd-build`
in this repo (that one is older and smaller); do not overwrite one with the
other without comparing them.

Run it like this, always in the background, with Henge kept in front:

    cd $C/Projects/bcd-fork
    HENGE_MAKE_JOBS=1 python3 -I ../../Shared/bcd-build --from N --to M \
        > $C/Shared/bcd-NNN-run.txt 2>&1
    echo "exit=$?" >> $C/Shared/bcd-NNN-run.txt

`Shared/bcd-list.txt` is the numbered step list. At the end of each run the
script prints notes listing everything it skipped or replaced. Never hide those.

### Switches the script understands

Each is an environment variable. Most are "set to turn the workaround off".

| Switch | What it does |
|---|---|
| `HENGE_TOOLS` | Where the Toolchain is. |
| `HENGE_SHARED` | Where the Shared folder is. |
| `HENGE_MAKE_JOBS` | Jobs for make (default 2; use 1). |
| `HENGE_SCRIPT_JOBS` | Jobs inside rewritten build scripts (default 1). |
| `HENGE_GNUMAKE`, `HENGE_INSTALL` | Paths of the real make and install programs. |
| `HENGE_NEXT_SHELL` | Shell used for configure scripts (default nbash). |
| `HENGE_OLD_SHELL` | Go back to the old shell. |
| `HENGE_MAKE_RESTART_EXIT` | make exits with 3 after it rewrites its own makefiles; the script starts it again with MAKE_RESTARTS set. |
| `HENGE_TOOL_GNULIB_SPAWN` | Lets gnulib-based tools (m4, bison) start helper programs the Henge way. |
| `HENGE_PLAIN_SCRIPTS` | Build scripts that contain configure+make are run from a generated copy named `NAME.henge.sh` that calls `henge_make`. The copy is made fresh each run. |
| `HENGE_KEEP_MAKEFILES` | cmake steps asking for "Unix Makefiles" are run from a copy that asks for Ninja. |
| `HENGE_KEEP_HOME` | FFmpeg checks need a HOME without spaces; `Shared/bcd-home` is used. |
| `HENGE_NO_CFGSTATUS` | config.status is re-run under the fixed shell. |
| `HENGE_NO_HOST_HEADERS` | Uses `include-host` stand-in for `mach/mach_vm.h`. |
| `HENGE_NO_STANDINS` | `/usr/bin/true` is replaced by `share/henge-standins/true-signed`. |
| `HENGE_NATIVE_FREETYPE` | Native Wine is configured `--without-freetype`. |
| `HENGE_SANITIZERS` | `-fsanitize` flags are dropped (through CCC_OVERRIDE_OPTIONS). |
| `HENGE_FAULT_CHECKS` | Checks that compile and then run a test program are **compiled only, not run** (`cc-compile-only`, `swiftc-compile-only`). |
| `HENGE_SWIFT_CHECKS`, `HENGE_SWIFT_ENV`, `HENGE_SWIFT_SKIP`, `SWIFTC_SOFT_TRAPS` / `HENGE_SWIFT_TRAPS` | Handling of the Swift check steps. |
| `HENGE_DOC_CHECKS`, `HENGE_PRIVATE_CHECKS` | Handling of doc and private-file check steps. |
| `HENGE_CC_NO_JIT_WP` | Compiler runs without the JIT write-protect switch. |

The iOS Simulator preview parts of the build are left out (no simulator on a
phone).

---

## 4. The shims, one by one

### 4.1 Tools that are not real files

`git`, `curl`, `patch`, `xz` and `shasum` work when typed in the Henge shell,
but there is no such file on disk. The shell looks the name up in
`T/bin/devtools.names` and runs `T/bin/devtools.py`.

Result: **the shell can use them; cmake, meson, ninja and make cannot.**
Anything those tools need from git or curl has to be done by hand first.

Also: `grep`, `sed`, `awk` and `make` are built into the Henge shell (no file).
There is no `xcrun`, no `zip` (use `ditto -c -k --keepParent`), no `pip`, and
programs cannot fork.

### 4.2 Real make and real shell: gnumake + nbash

The built-in make and built-in shell are not good enough for configure
scripts. The working set is:

- `T/bin-next/gnumake`, **called by its full path** (the built-in make wins on
  PATH), **one job**.
- `T/bin-next/nbash` as the shell: `CONFIG_SHELL=<nbash>` for configure and
  `SHELL=<nbash>` for gnumake (without it gnumake cannot start `./script`).
- Tell configure where the basic tools are, because they have no file:

      GREP=grep EGREP='grep -E' FGREP='grep -F' EGREP_TRADITIONAL='grep -E'
      SED=sed AWK=awk
      ac_cv_path_install="<T>/bin-next/install -c"
      MKDIR_P="<T>/bin-next/install -c -d"

- `--build=x86_64-apple-darwin` so configure believes it is cross-compiling and
  **runs no test programs** (a test program that crashes takes Henge with it).
  `HENGE_CONFIGURE_RUN_TESTS=1` turns that off.
- `_as_can_reexec=no` so configure does not try to restart itself.
- Makefiles not made by autoconf: `make install INSTALL=<T>/bin-next/install`.

For packages that use gnulib (m4, bison, GnuTLS and others) also give these
answers so risky tests are not run:

    cross_compiling=yes
    gl_cv_func_printf_directive_n=no
    gl_cv_func_printf_enomem=no
    sv_cv_sigaltstack=no

(The `%n` printf test aborted the whole app.)

### 4.3 nbash: what was fixed

Source: `tools/phone-kit/sh.c`. Backups are `sh.c.bak-*` next to it and
`nbash.bak-*` in `bin-next`. Fixes, oldest first:

1. `exec` redirections keep their own table (`exec_io`) instead of really
   changing file numbers 0 to 9. Really changing them killed Henge.
2. Shell variables are kept in the shell's own list (they used to leak into
   Henge's environment).
3. Backticks inside double quotes. Before this, `configure.lineno` looped for
   ever and iOS killed Henge at 6.6 GB. A 100-deep guard on `eval` was added.
4. Built-in `cat` understands `-`.
5. `>&$4` style redirects.
6. Backticks inside unquoted here-documents.
7. Restore after exec, the way libtool uses it
   (`exec 5<&0 <file ... exec 0<&5 5<&-`).
8. `$(( $* ))` and `x=$*`.

Known nbash bug still open: `break 2` leaves only one loop. Workaround used so
far: move the `.la` file libtool is looping over out of the way.

### 4.4 The file number 0 to 2 clash (fixed in Henge itself)

Tools run inside Henge's own process. When a tool closed its standard input it
closed Henge's real file number 0, and the next file opened got that number;
m4 then failed with "read error".

- 101.174: closing stdin from a tool is ignored; each new tool run puts
  `/dev/null` on any free number 0 to 2.
- 101.175: closing the shared input stream is ignored too.
- 101.168: hook for `pthread_key_delete`.
- 101.167 and later: `HENGE_TOOL_GNULIB_SPAWN`.
- 101.172: the cap on copies of a tool loaded at once (was 4, which hung
  nested make) now waits 2 seconds and then allows up to 16.

### 4.5 m4, flex, bison: `bt2.sh`

`Shared/bt2.sh` (copy in `docs/bcd-phone-build/`) builds m4 1.4.19, flex 2.6.4
and bison 3.8.2 from tarballs in `Shared/henge-sources/tools` into
`T/opt/<name>` (the previous ones go to `opt-old`). Work folder
`Projects/BCD-Toolkit/b2`, log `Shared/bt2-log.txt`.

- It has no first line naming a shell: **run it with nbash by full path**.
- Patches in `Shared/bt2-patches`: `flex-nofork.py` + `.c` (flex without
  fork) and `bison-nochdir.py`.
- Configure arguments: `--disable-nls --disable-dependency-tracking`,
  `CC=cc CFLAGS="-O1 -w -I$T/stub-include"`, plus the answers from 4.2.
  bison also gets `gl_cv_func_posix_spawn_works=yes`.
- The older `Shared/bt.sh` crashed Henge. Do not use it.

bison has an old app-folder path baked in. Whenever something calls bison:

    export BISON_PKGDATADIR=$T/opt/bison/share/bison
    export M4=$T/opt/m4/bin/m4

### 4.6 Stand-ins

- `T/bin/strip` does nothing (prints "left ... unstripped"). Libraries built
  on the phone are bigger than on a Mac.
- `share/henge-standins/true-signed` replaces `/usr/bin/true`.
- `include-host` holds a stand-in `mach/mach_vm.h`; `stub-include` holds
  stand-in headers for the tool builds.
- "Compile only" wrappers: checks that would build and run a test program are
  built but not run.

### 4.7 cmake (used for MoltenVK, step 264)

`T/bin/cmake` + ninja, one job, `-DCMAKE_TOOLCHAIN_FILE=$T/henge.cmake`.

- cmake's own downloader (`file(DOWNLOAD)`) **crashed Henge**. Download first
  with the shell's curl into the cache folder
  (`CPM_SOURCE_CACHE/cpm/CPM_<version>.cmake`) and point each package at a
  local folder with `-DCPM_<name>_SOURCE=<folder>`.
- cmake cannot call git: pass `-DGIT_EXECUTABLE=<T>/bin/python3` and write any
  generated version header by hand after each configure.

MoltenVK v1.4.2 (commit db66022459ffb663aa2b50f6b018bc2e124f5edf):

- The stock script `bcd-fork/build/moltenvk-ios/build.sh` needs git clone,
  `fetchDependencies` and xcodebuild. None of that is possible on the phone.
  It was **not changed**; a separate route was used.
- `Shared/mvk-cmake-configure.sh`: MoltenVK's own CMake build, with the
  Objective-C compilers set by hand, `-DAPPKIT_LIBRARY=` pointing at the SDK's
  `UIKit.framework` by full path, the five `-DCPM_..._SOURCE=` folders under
  `MoltenVK/External`, tests off, and
  `-DCMAKE_SHARED_LINKER_FLAGS=-framework CoreGraphics`.
- `Shared/mvk-build.sh`: runs that, writes
  `MoltenVK-build/MoltenVK/mvkGitRevDerived.h`
  (`static const char* mvkRevString = "db66022";`), then
  `ninja -C MoltenVK-build -j1`.
- Staged by hand: `bcd-fork/app/Madeira/gl/libMoltenVK.dylib` (5,688,072
  bytes), `libMoltenVK.version`, and the four license files in
  `app/Madeira/licenses/`.

### 4.8 meson (used for Mesa, step 265)

- No pip. meson, mako, markupsafe, yaml and packaging are unpacked in
  `$C/toolchains/mesa-pytools/site` (by `Shared/mesa-pytools-install.py`).
  Run meson as `T/bin/python3 -m mesonbuild.mesonmain` with `PYTHONPATH` set
  to that folder.
- Cross file `Shared/mesa-henge-ios-arm64.cross`: a copy of bcd-fork's
  `build/mesa-ios/ios-arm64.cross` with `xcrun` replaced by full paths to
  `T/bin` clang, clang++, ar, strip and the SDK, `pkg-config = 'false'`, and
  `[properties] needs_exe_wrapper = true`. The original keeps its license
  header and credit.
- `Shared/mesa-setup.sh` then `Shared/mesa-build.sh` (ninja, one job; sets the
  bison variables from 4.5). Options: softpipe + zink, OSMesa on, no LLVM, no
  GLX/EGL/GBM, shader cache on, `-Dmoltenvk-dir=$C/toolchains/MoltenVK`.
- Staged: `bcd-fork/app/Madeira/gl/libOSMesa.dylib` (15,798,320 bytes, not
  stripped) and `libOSMesa.version` ("mesa-25.0.7").

---

### 4.9 The Windows cross-compiler (llvm-mingw)

`bcd-fork/toolchains/llvm-mingw-20260421-ucrt-macos-universal` runs on the
phone. In its `bin`, the names `<target>-w64-mingw32-clang` and `-clang++` are
links to one small shell script (`clang-target-wrapper.sh`); `-windres`,
`llvm-windres` and `llvm-rc` are real programs. From the shell the script
names work. Python cannot start a `#!` script directly here: run it as
`[nbash, script, ...]`.

### 4.10 A tool cannot start another tool: `henge-windres.py`

A compiled program running inside Henge cannot launch another program
(`posix_spawn failed`). The shell and Python can. This broke `windres`, which
starts clang to pre-read the `.rc` file ("windres version.rc failed", steps
426, 428, 429).

`docs/bcd-phone-build/henge-windres.py` (lives in `Shared`) does the two halves
as separate runs:

    clang -E -xc -DRC_INVOKED [-I/-D/-U ...] in.rc -o out.henge-pp.rc
    windres --no-preprocess -I <folder of in.rc> ... (in.rc swapped for the temp file)

Do not add `-P` to the first line: the line markers are needed, without them
llvm-rc says "Invalid token". The temp file is always removed.

    python3 -I henge-windres.py REAL_WINDRES CLANG [windres arguments...]

`bcd-build` sets `HENGE_WINDRES_HELPER` and, in the copies of step scripts it
makes (`*.henge.sh`), turns a line `WINDRES="$MINGW/<target>-windres"` into a
shell function that calls the helper. `HENGE_WINDRES_SH` picks a different
shell for the wrapper script. `HENGE_PLAIN_SCRIPTS=1` turns all rewriting off.
Tested by hand for arm64ec and i686, and in the real build: step 429 passes
with it.

Step 426 failed for a different reason, now fixed. Both Henge shells hand
**every** plain variable to the programs they start, as if it had been
exported (real bash keeps them private). The step script sets
`CC="$MINGW/arm64ec-w64-mingw32-clang"` for itself, then runs
`python3 "$R/tests/host/check-x64-graphics-entry.py"`, which reads `CC` from
its environment to build a small check for the phone itself. It got the
Windows cross compiler, a `#!` script Python cannot start. In its script
copies `bcd-build` now puts `CC="<host cc>" CXX="<host c++>"` in front of such
`python3 "$R/tests/host/...` lines when the script sets `CC=` itself. A
`VAR=x command` prefix works properly in both shells.

### 4.11 `ar` is a stand-in: `ws-pack.py`, `archeck.py`

`T/bin/ar` can only create libraries: no `d`, `x` or `t`. `llvm-objcopy`
returns 127 when the code area is full.

- `ws-pack.py OBJDIR OUTDIR`: does the last stage of
  `build/wineserver/build.sh` (step 412) by hand: swaps in the patched objects
  and renames the 12 clashing names (what `llvm-objcopy --redefine-sym` would
  do).
- `archeck.py LIB.a FOLDER`: checks that every object inside a library matches
  the object files in a folder.

### 4.12 Other limits found

- A C++ program built and run inside Henge cannot catch its own exceptions
  (ends with 134). This blocks step 424. Needs a fix in Henge itself.
- After very many Python starts in one launch, every extension module fails to
  import (`ImportError ... PyInit_`). Do not drive loops from Python; restart
  Henge. Check: `python3 -I -c "import _struct,math,zlib"`.
- When the code area is full, tools return 127 and `henge-native.log` says
  "the executable region is full". Count those lines before a long run.

## 5. Limits of the Henge shell to remember

- The built-in bash drops one argument on `shift N` inside a function.
- Neither shell runs `for ((i=A; i<B; i++)); do`. `bcd-build` rewrites these
  in its script copies.
- Empty arrays and `<(...)` are broken in both shells. `set -e` is unreliable.
- `getconf` does not exist: pass `JOBS=1`.
- Every plain variable is handed to started programs as if exported (4.10).
  Use a `VAR=x command` prefix to give a program a different value.
- With `set -e`, a last line of the form `A && fail ...` ends the script
  silently when `A` is false. `bcd-build` adds `|| true` to such
  `&& fail` / `&& die` lines in its script copies.
- `head -c`, `tail -c` and `wc -c` give wrong results; byte counts printed by
  step scripts cannot be trusted.

- No `cd -` (no OLDPWD). Always use full paths.
- `head -c`, `tail -c`, `wc -c` give wrong answers. Use python for sizes.
- `T/bin/mkdir` is broken. Use `bin-next/install -d` or python.
- `/tmp` is not writable.
- The built-in bash runs `for a in "$@"` once with an empty value.
- The built-in make is found before any make on PATH.

---

## 6. Crash lessons

- Every tool runs **inside Henge's own process**. A tool that crashes takes
  the whole app down.
- The memory area for loaded tool code (1.5 GB) only grows until Henge is
  restarted. Long builds may need a restart between big steps.
- Keep Henge in front during long jobs; iOS stops it in the background.
- Running a second MoltenVK program in the same launch crashes.
- Do not put a `.git` folder in Projects (slow start).
- `bin-next/make` crashed Henge at step 251. Use `gnumake` only.
- After any crash: read the logs first, explain, and ask before running again.
- **Step 326 crashes Henge. Never run it on the phone.**
- cmake's own downloader crashes Henge; fetch files another way first.

---

## 7. Step status

| Steps | What | State |
|---|---|---|
| up to 245 | earlier steps | done before this work |
| 246 to 263 | Wine native tools (247: configure, ends in `|| true`), GMP, nettle, GnuTLS (257), FFmpeg (261) and the steps between | done |
| 264 | MoltenVK v1.4.2 | built with cmake + ninja, staged, **not run** |
| 265 | Mesa 25.0.7 | built with meson + ninja, staged, **not run** |
| 266 | | not needed |
| 267 | check | failed (nbash `BASH_SOURCE`); does not block |
| 268 to 400 | KosmicKrisp, shader translator, patched MoltenVK, Wine patches and more | worked through on the phone, with the exceptions below. Per-step detail is in the run logs. |
| 307, 318, 320, 333 | | cannot run on the phone (phone limits) |
| 326 | | **never run: crashes Henge** |
| 329, 357, 358 | | failed; cause not proven |
| 375 | | cannot run on the phone |
| 378 | | patched by hand |
| 383 | | not verified |
| 386 | | one sub-test FAIL |
| 389, 390 | | downloads missing |
| 401 to 410 | | see the run logs |
| 411 | | ok |
| 412 | wineserver pack | done by hand with `ws-pack.py` (4.11) |
| 413 to 419 | | ok |
| 422 | LuaJIT | failed (allowed to fail); source missing |
| 424 | | phone limit: C++ exceptions (4.12) |
| 425, 427 | | ok |
| 426 | DXGI DLL | **passes** after the `CC` fix (4.10). It warns that the source build does not reproduce upstream's `dxgi.dll` exactly; the byte count it prints is wrong (`wc -c`, section 5) |
| 428 | D3D11 DLL | not yet proven. Same `CC` cause as 426. The rerun after the fix stopped in the first second only because Henge's code region was full and `llvm-readobj` could not load. Rerun after a Henge restart |
| 429 | D3D9 x64 DLL check | **passes** with the windres helper (4.10), temp-file check included |
| 430 | fault report check | failed before: it found the driver's own `tools/*.henge.sh` copy. The driver now removes its copies after each step (`HENGE_KEEP_COPIES=1` keeps them). Not rerun yet |
| 431 to 433 | | not run yet |
| 434 to 441 | FEX for iOS (438 is the build) | not started |
| 442 onward | the rest | not started |

Run logs are in `Shared` as `bcd-*-run.txt` and `mesa-*-run.txt`.

---

## 8. What comes next

1. Restart Henge (code region full), rerun 428, then 430 to 433, then the FEX
   steps 434 to 440.
2. Step 271, KosmicKrisp. The stock script needs things the phone does not
   have yet:
   - LLVM 21 or 22 **with its cmake files** (`T/opt/llvm` has none),
   - downloads of SPIRV-Tools, SPIRV-Headers and the SPIRV-LLVM-Translator,
   - a tool built for the phone itself (`mesa_clc`) that is run during the build,
   - Mesa 26.x.
   It needs a hand-made route like the ones in 4.7 and 4.8. Ask first.
3. Tools still missing: autoconf, automake, p7zip, zstd, go, node, texinfo,
   gnu-sed, coreutils.
4. Smaller open items: `cd -` in the Henge shell; nbash `break 2`; built-in
   shell bugs; gnumake starting `./script` without SHELL; broken mkdir; a real
   strip; `wc/head/tail -c`; `NOTES.md` entries for 101.169 to 101.178;
   bcd-build's handling of a partly filled cache.
5. Later: "dev mode" inside Henge (file list, editor, Run Tests, output first;
   AI chat after).

---

## 9. Henge versions and saves

- Current build number 101.178; the next IPA is 101.179. Raise the number for
  every IPA and keep the last working IPA in Shared.
- Saved to GitHub, branch `bcd-tools`, folder `Henge-source`:
  101.151 to 101.168 in one save, 101.169 to 101.178 in the next, then this
  documentation.
- `NOTES.md` covers 101.160 to 101.168 in detail.

---

## 10. House rules for whoever continues

- Ask before re-running configure, `bt2.sh` or a real make; ask before
  starting any bin-next shell in a build; do not stop or restart the main
  build without asking.
- Long jobs: background, one job, Henge in front.
- Back up before changing (`cp -n`), run Python with `-I`.
- Downloads are untrusted: own empty folder, scripts kept elsewhere.
- Changes under `core/` go behind an `HV_*` switch that is off by default.
- Never change the bundle id. Keep the existing credits.
- Save to GitHub only on `bcd-tools` (or a branch the user names), never
  `main`. Never save `kit/`. Madeira folders stay offline.
- No secrets, keys, log addresses or personal details in anything saved.
- Say plainly when something was built but not run, or skipped.
