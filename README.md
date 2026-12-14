<p align="center">
  <img src="ios/Henge/AppIcon.icon/Assets/grokactions.png" width="120" height="120" alt="GrokActions">
</p>

<h1 align="center">GrokActions</h1>

<p align="center">Build iPhone apps on your iPhone, with Grok.</p>

GrokActions is its own app, built from [Foundry](https://github.com/Tomba247/Henge/tree/foundry-0.4.0) 0.4.0
by **Tomba247**, which is built on [Henge](https://github.com/Leviidev/Henge) by **Leviidev**. Henge's engine,
its JIT and running Mac programs on the iPhone are Leviidev's and Henge's contributors' work; the coding
terminal, the toolchain and the Linux machines are Tomba247's. GPL-2.0-or-later, like both.

It installs beside Foundry and Henge (its own bundle ID, `com.grokactions.app`), and its builds come from
GitHub Actions: **[download the newest IPA](../../releases/latest/download/GrokActions.ipa)**.

---

<p align="center">
  <img src="FoundryIcon-1024.png" width="120" height="120" alt="Foundry">
</p>

<h1 align="center">Foundry</h1>

<p align="center">Build iPhone apps on your iPhone.</p>

Foundry is a workshop for building IPAs right on the phone. You talk to
Claude Code in the Claude tab, and it drives a full toolchain that runs on
the device: clang, Swift, Rust, meson, cmake, GNU make, and the shims we
wrote to make them work inside an iOS app.

Foundry was used to build Madeira from source, link it, pack the IPA and
install it — with no Mac.

## What is inside

- **Claude tab** (first tab) — the Claude Code terminal.
- **Dev mode** (on by default) — runs compilers and build tools inside the app.
- **Linux machines** — small Linux VMs for tools that need Linux.
- **Engine** — the Henge engine (JIT, memory, devices). See
  [docs/architecture.md](docs/architecture.md).
- **The macOS parts** of Henge are still in the app but moved to the back.

## First steps

**New here?** Start with **[docs/GETTING-STARTED.md](docs/GETTING-STARTED.md)**: install,
add a toolchain, start Claude Code, build your first IPA. The toolchain is not included
(it has Apple parts); **[docs/BUILD-YOUR-TOOLCHAIN.md](docs/BUILD-YOUR-TOOLCHAIN.md)**
shows how to make your own.

**Coming from Henge?** Foundry uses the same package ID as Henge (`com.henge.app`), so it
installs **over** Henge and keeps all of Henge's files: Toolchain,
Toolkit, your Linux machines and Macs stay where they are. Nothing needs
copying.

Claude Code is **not** bundled. If you already had your own `claude`
program in Henge, it is still there.

If anything goes wrong, reinstall the previous release from the Releases page.

## Build helpers

`tools/foundry/` holds the shims we made:

| File | What it does |
|---|---|
| `build-env.sh` | sets up the build environment (paths, GREP/SED/AWK) |
| `ws-pack.py` | packs static libraries (stand-in for `ar`) |
| `archeck.py` | checks archives |
| `henge-windres.py` | Windows resource compiler without spawning tools |
| `readobj_shim.py` | stand-in for llvm-readobj in checks |

All the workarounds are written down in
[docs/BUILD-NOTES.md](docs/BUILD-NOTES.md).

## Credits and license

Foundry is built on [Henge](https://github.com/Leviidev/Henge) by
**Leviidev**. Henge, its engine and running macOS on iPhone are Leviidev's
work. Tomba247 made Foundry: the Linux machines, the coding terminal and
the toolchain for Claude Code.

GPL-2.0-or-later, like Henge. See [LICENSE](LICENSE). The old Henge readme
is kept at [docs/README-henge.md](docs/README-henge.md).
