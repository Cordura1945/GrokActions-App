# Build your own Toolchain

Foundry builds code with a folder called `Projects/Toolchain`. We **do not ship it**, because parts
of it belong to Apple (the iPhone SDK, clang and Swift from Xcode) and may not be redistributed.
You make your own copy from software you are allowed to use. It is for your own use only.

You need a Mac with Xcode **once**, for the Apple parts. Everything else is free and open source.

**No Mac? Use the macOS VM built into Foundry.** Foundry can still run macOS on the phone
(the engine by Leviidev). Start the macOS VM in Foundry, install Xcode and Homebrew inside it,
and do Step 1 there. It is slower than a real Mac, but it works the same. Then use the VM's
shared folder to move the finished `Toolchain` folder into Foundry (see Step 2).

---

## What ends up in the folder

```
Projects/Toolchain/
  bin/            clang, ld, swiftc, python3, cmake, ninja, sh ...   (from Xcode + Homebrew)
  bin-next/       nbash and gnumake (built on the phone, see step 3)
  lib/            libraries for clang and Swift                        (from Xcode)
  sdk/iPhoneOS.sdk                                                     (from Xcode - Apple's)
  python/         Python standard library                              (from Homebrew)
  opt/            bison, m4, flex, llvm (lld), pkgconf                 (step 4)
  share/cmake     cmake modules
  henge.cmake     cmake settings for the phone
  henge-build-env.sh   environment every build uses (copy from tools/foundry/build-env.sh)
  HENGE-BUILD-NOTES.md copy of docs/BUILD-NOTES.md
```

Size: about 3 GB.

## Step 1 - On a Mac (or Foundry's macOS VM): make the base folder

Needs Xcode and Homebrew (`brew install python cmake ninja`). Set `BREW` to Homebrew's folder:

```
BREW=/opt/homebrew zsh tools/phone-kit/make_toolchain.sh ~/Desktop/Toolchain
```

This copies clang, ld, Swift, the iPhone SDK and Python out of Xcode and Homebrew, keeps only the
arm64 parts and builds the small shell `sh` from `sh.c`.

## Step 2 - Copy it to the phone

Zip `~/Desktop/Toolchain`, AirDrop it to the phone, and unpack it in the Files app into
Files › On My iPhone › Foundry › **Projects**, so you get `Projects/Toolchain/bin/clang`.

**Used the macOS VM?** Copy `Toolchain` into the VM's shared folder. It shows up in
Files › On My iPhone › Foundry › **Shared**. Move it from there into **Projects**.

Then open Foundry (with JIT on) and in the terminal check:

```
Projects/Toolchain/bin/clang --version
```

## Step 3 - On the phone: build nbash and gnumake

These two are needed for real builds (the built-in shell and make are too limited).
Ask Claude in Foundry:

> Build nbash from tools/phone-kit/sh.c into Projects/Toolchain/bin-next/nbash, then download
> GNU make 4.4.1 and build it with tools/phone-kit/gmake/build.sh into bin-next/gnumake.

`gmake/build.sh` builds make without running configure (configure crashes the phone).

## Step 4 - Extra tools in opt/

Only needed for bigger ports (autotools projects, Windows cross builds):

| Tool | Where from | Notes |
|---|---|---|
| bison, m4, flex | Homebrew bottles (arm64 macOS), download on the phone | Install names rewritten to `@loader_path/../lib`, then ad-hoc re-signed |
| llvm + lld | Homebrew bottles | gives ld.lld, llvm-ar, llvm-dlltool, llvm-rc, llvm-readobj |
| pkgconf 2.3.0 | source tarball, built by hand with cc | hand-written config.h, no configure |
| standins/bin/sysctl | tiny script | answers `sysctl -n hw.ncpu` |

Ask Claude: "Set up opt/ as in BUILD-YOUR-TOOLCHAIN.md step 4". Big downloads: use Foundry's
download tool, then unpack with Python (`lzma` + `tarfile`), not `tar` from stdin.

## Step 5 - Optional extras

- **Windows cross compiler (llvm-mingw):** download the `ucrt-macos-universal` release from the
  llvm-mingw GitHub page (20260421 is tested) and unpack it with Python. windres cannot start the
  preprocessor on the phone, so use `henge-windres.py` (step 6).
- **Rust:** download the `stable` channel manifest and the aarch64-apple-darwin parts listed in it
  from static.rust-lang.org. Proc-macros link as macOS, so they need a macOS SDK stub
  (`macsdk/`). Make it on a Mac with Xcode (or in Foundry's macOS VM): those `.tbd` stubs are Apple's too, so they stay private.

## Step 6 - The helper shims

Copy everything in `tools/foundry/` to `Documents/Shared/`:

| File | What it does |
|---|---|
| `build-env.sh` | Copy to `Toolchain/henge-build-env.sh`. Sets PATH, nbash, gnumake, JOBS=1 |
| `henge-windres.py` | Windows resource compiler that works without starting other programs |
| `readobj_shim.py` | Stand-in for llvm-readobj when it cannot start |
| `ws-pack.py`, `archeck.py` | Make and check `.a` archives (the phone's `ar` is limited) |
| `henge-appicon.py` | Puts an app icon into a built IPA |

## Step 7 - Back it up (private)

Zip the folder with Python, since the phone has no `zip`. Some Rust files are dated before 1980,
which zip cannot store, so give those a 1980 date:

```
python3 -I -c '
import os, zipfile, time
src = "Projects/Toolchain"
with zipfile.ZipFile("Shared/my-toolchain.zip", "w", zipfile.ZIP_STORED, allowZip64=True) as z:
    for root, dirs, files in os.walk(src):
        dirs[:] = [d for d in dirs if d != "module-cache"]
        for f in files:
            p = os.path.join(root, f)
            if not os.path.exists(p): continue
            if os.path.getmtime(p) < 315532800:
                i = zipfile.ZipInfo(p, (1980,1,1,0,0,0)); i.external_attr = (os.stat(p).st_mode & 0xFFFF) << 16
                z.writestr(i, open(p, "rb").read())
            else:
                z.write(p)
'
```

Run it from the Documents folder. Keep this zip to yourself (see the end of this page).

## Check it works

```
nbash -c '. Projects/Toolchain/henge-build-env.sh; echo "int main(){return 0;}" > t.c; cc t.c -o t && echo OK'
```

If you see `OK`, ask Claude to build something.

---

### What is copyrighted and must never be shared

- `sdk/iPhoneOS.sdk` and anything else copied from Xcode (clang, ld, Swift, `lib/`).
- macOS SDK stubs (`dl-rust/macsdk`, `macsys`).

Keep your Toolchain zip private. Share the scripts and this guide instead.
