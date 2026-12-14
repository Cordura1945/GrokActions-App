# Notes (2026-11-25). See CLAUDE.md and project_help first.
"Maintainer" = another Claude session, on a Mac that goes back on 2026-11-25.

- 101.139 was built on the phone by 101.138 (37.7 s, IPA 34817521 bytes; only CFBundleVersion changed). Installed, starts, JIT selftest PASS (seen in Documents/henge.log). Not tested on it: Tomba 2, games, Mac and Linux machines.
- Changing Henge (only when the user asks): edit here, show the difference, raise CFBundleVersion in henge-project.json "info" (next 101.140), build; the user signs and installs over the old one, never deletes Henge. Suggest keeping the last working IPA (139, and 138) outside Henge.
- Maintainer: from 138 on a C-only change is linked; still confirm it in the built program, for example with a string you added.
- Maintainer: after the Henge build 1197 of 1536 MB of the JIT region was in use, not given back until Henge restarts. Tomba 2 loaded: 1226 MB. Restart between building Henge and running Tomba 2 (doing both is untested).
- `wc -c < file` prints lines and bytes; use `wc -c file`. wc is the sh in kit/app/henge-tools.z, so sh.c here does not change it.
- Logs: live ones are Documents/henge.log and henge-prev.log. Shared/henge.log is an old copy. MoltenVK errors go there, not into a game's log.
- Henge in the background during a run: iOS refuses GPU work, the Vulkan device is lost, a game may carry on with garbage pictures. Check henge.log for mvk-error before trusting any recording.
- The app container's folder changes with each install: use relative paths.
- henge-project.json.before-139 is the settings file before the version change.
- Never github_save kit/; no uploads without the user's agreement.
- Do not run henge132-test/alias.c: code through a second mapping (TL_CODE_ALIAS) very likely does not run on this iPhone; it ended the terminal with a Bus error. Direct memory (HV_EL0_WINDOW) is for Mac guests only.
- Tomba 2's big zero-filled buffers were moved to mmap: about 840 -> 420 MB of the 1536 MB region.
- Session 28: user wants to work on Henge, code cache size. Reading henge-ios-jit.c.
- Session 28: reading tl_tool.h memory tracking for the second-start crash.
- Session 28: 101.140 change: anonymous tool memory tagged 251; at a run's end only still-tagged ranges are unmapped (tl_tool.h; backup ../Henge-backup). Building.
- Session 28: 101.140 built (see version/string check). NOT installed.
- Session 28: 101.140 BUILT with the tag check (strings checked). NOT installed or run.
- Session 29: 101.141: maps remember their VM object; end of run frees only unchanged ones and LOGS every freed range >= 256 KB (match against the next crash address). Building.
- Session 29: 101.141 build result above.
- Session 30: 101.141: second start crashed at 0x7077352FC0, NOT in any freed range >=256 KB (all 18 'let go', none 'no longer'). End-of-run freeing ruled out (big blocks).
- Session 33: SECOND-START CRASH ISOLATED: with Tomba2's own Metal layer (no MoltenVK) three starts in one launch work; with MoltenVK the second start always ended the terminal (fault reported by Bun's handler, any thread; addresses near the dead run's malloc memory). MoltenVK leaves system-held references (notifications, dispatch, Metal callbacks) into the program's zone/images that Henge frees. 101.140/141's map checks did not cause or fix it. Henge-side fix idea: keep the zone and images of a program that loaded MoltenVK (or any ObjC/Metal user) instead of freeing them at replacement.
- Session 34: USER: Henge is the priority. Plan 101.142: (1) keep the zone of a program that loaded a framework (MoltenVK) instead of destroying it; (2) background warning for run_program/program_command; (3) Toolkit/bin on the terminal's PATH.
- Session 34: 101.142 written (keep framework users' heap; wasAway note; Toolkit/bin in terminal folders). Building.
- Session 35: USER: forget Vulkan, focus on memory. Framework-keep change REMOVED from 101.142 (only away note + Toolkit path remain).
- Session 35: 101.142 adds REGION REUSE: idle tool copies (not sh/python3, not slots) are let go when a load does not fit; their room is given back after a once-only guarded probe that it runs code again. Building (C part; Swift may need a fresh Henge).
- Session 35: 101.142 C part COMPILES; the Swift step needs a fresh Henge (region full in this launch, the very problem). Next: restart Henge, build Henge-source FIRST, check strings 'room given back runs code', 'Toolkit/bin', 'Henge was in the background while it ran'.
- Session 36: 101.142 build result above.
- Session 37: 101.142 test begins.
- Session 37: 101.142: Toolkit by name WORKS for Mach-O (imgsheet); scripts fail ('is not a 64-bit Mach-O file'): next build should run #! scripts with their interpreter. Region test next.
- Session 37: 101.142 RESULT: iOS refuses r-x on pages once made rw ('vm_protect r-x refused'); reuse impossible, eviction freed nothing. 101.143 written: reuse REMOVED, reserve of 512 MB before extra tool copies, #! scripts run by name. Needs a fresh Henge to build (Swift).
- Session 37: 101.143 source ready (strtok_r). Build needs a fresh Henge.
- Session 38: 101.143 build result above.
- Session 39: 101.143 test begins.
- Session 39: 101.143: Toolkit scripts by name WORK (rawdiff). Reserve worked for libtool, NOT clang (4 copies); Swift's lib_CompilerSwiftSyntax.dylib did not fit (~190 MB free).
- Session 39: 101.144: copies counted/reused by file (dev+ino), not path (clang came by two names, so the reserve missed it). Needs fresh Henge to build.
- 101.144 also logs each loaded tool's full path.
- Session 40: 101.144 build result above.
- Session 41: 101.144 test begins.
- Session 41: 101.144 WORKED (Henge built after the game; 3 clang copies, then reserve held; 1501/1520 MB). Two-names theory WRONG (same path). 101.145: copies being loaded count against the reserve (g_tool_loading).
- Session 41: 101.145 BUILT in the same session (on 101.144), not installed.
- Session 42: 101.145 test begins.
- Session 43: blank lines removed; 101.146 nested fix applied (backup tl_tool.h.145). Building.
- Session 43: 101.146 built (see version).
- Session 44: 101.146 test begins.
- (blank lines added for the test: remove after)
- Session 45: 101.146 HUNG too (nested check never matches: tools start from a fresh thread). Source REVERTED to 101.144's tl_tool.h, version 101.147; test blank lines removed. Building for the user.
- Session 45: 101.147 (= 101.144 behaviour) built; copies in Shared/Henge-101.147.ipa and Henge-backup/.
- Session 46: 101.147 INSTALLED (JIT ok, Toolkit by name ok). STATE: = 101.141 + background note + Toolkit/bin path + #! scripts + 512 MB reserve before extra tool copies (copies counted by file). DO NOT count copies still loading or make same-tool requests wait: a tool's copy asks from a fresh thread, so clang->clang (and sh->sh) deadlocked builds (101.145/146). Memory of the code region is never reusable (iOS refuses r-x after rw).
- Session 47: 101.148: crash_log wraps the terminal program's sigaction (SEGV/BUS/ILL/FPE): logs the faulting thread's stack, then calls its handler. Building.
- Session 47: 101.148 built; Shared/Henge-101.148.ipa. Not installed.
- Session 48: 101.148 installed; Claude starts fine.
- Session 48: USER asks: smoother touch scrolling up in the terminal; a way to scroll up from the keyboard.
- Session 48: 101.149: terminal scrollback scrolls by the point (sub), pg↑/pg↓ keys, Page Up/Down and shift+arrows on hardware keyboards. Building.
- Session 48: 101.149 built (smooth scroll + page keys + crash logger); Shared/Henge-101.149.ipa. Not installed.
- Session 49: USER: 101.149 keyboard input super laggy (crash logger never fired: not it). Wants iOS-native scrolling (fast, snappy, bouncy). Plan 101.150: UIScrollView drives the scrollback.
- 101.150 built: UIScrollView scroller (insert at 0, off while selecting/full-screen), own pan gated. Backup MacTerminal.swift.149.
- Session 49: BUG github_save: URLSession caches GET git/ref (GitHub max-age=60) -> stale base -> 422 not a fast forward on quick pushes. Fix: cachePolicy reloadIgnoringLocalCacheData in ProjectTools request(). Pushed henge-files main; release via .github/workflows/make-release.yml + release/Henge.ipa.part0-3.
- 101.151 built: /henge/bin/<any tool> visible to programs (seen/is_bin_tool in henge-tl-term.c) so Claude Code finds git; github requests reloadIgnoringLocalCacheData. Toolchain/bin/git symlink + devtools.py git logging (backup Henge-backup/devtools.py.orig) are temporary.
- 101.152 built: ultrareview fixes (reserve scales with region + 2 s wait cap; #! args kept, env -S; argv freed; SIG_IGN passthrough; tool_find per-folder names; selection snaps to row; scrollSmooth removed). Not run yet.
- 101.153 built: selection fix (scroller pan requires hold to fail; menu on .cancelled too). USER on 101.151: hold selected a word but no drag/menu.
- 101.153 RELEASED: henge-files tag v101.153 (Make release workflow, 2026-11-26 03:27 UTC); main already matched the local files. Selection fix still untested by the user.
- Session 50: USER on 101.153: hold selects NOTHING. 101.154: hold gets HoldGate (simultaneous with all but taps) instead of scroller pan require(toFail:); at began the scroller pan is switched off/on (cancels it); a hold on a space selects one cell; highlight row fixed when part of a row shows; henge.log 'terminal: hold began/ended/CANCELLED'. Backup Henge-backup/MacTerminal.swift.153, Shared/Henge-101.153.ipa. Building.
- Session 50: 101.154 BUILT (HoldGate in binary, Info.plist 101.154); Shared/Henge-101.154.ipa. NOT installed. Test: hold on text, drag, let go; then read henge.log 'terminal: hold'.
- 101.155: terminal selection handles (drag to change what's chosen), Select All and Select Line in the hold menu. Built, not yet run.
- 101.156: from the Triptych fork (GPL-3.0; backup ../Henge-backup/before-triptych-101.155): upstream Henge PRs 73, 112, 130, 137, 144, 147, 148 (GPU busy stats, vPMU SRAM seed for macOS 27.2 restore, TXM detection, JIT network advice, RSD port resolver). Triptych's TLBI block fix behind HV_TLBI_BLOCK=1 (off by default; macOS behaviour unchanged when off). PR 78, 109, 133 were already in. Skipped: Windows-only patches, JIT region patches, PR 121/138/145/146. BUILT (30.8 s; HV_TLBI_BLOCK string and version checked in the IPA; copy in Shared/Henge-101.156.ipa). NOT installed or run.
- 101.157: Mac Apps imports .zip (stored/deflate, zip64, symlinks, CRC checked) and flat .pkg (xar TOC, pbzx/xz, gzip or plain cpio payloads) with Henge's own tl/dmg/archive.c (written here, nothing taken from Triptych). henge_tl_import_zip/pkg unpack into Mac Apps/.import-XXXXXX, move .app folders (any depth) and programs (zip top level, pkg bin folders) out, remove the rest; a .dmg/.pkg inside a zip is imported if nothing else is. No core/ change. Backup ../Henge-backup/before-101.157. Installed and starts on the phone; zip/pkg import itself not run (user chose to skip testing).
- tools/ios-kit/bcd-build (no IPA change): runs BCD's build-ipa.yml in the macOS VM with Xcode. Checked here only with --list (914 steps) and --dry-run (888 would run, no errors); NOT run in a VM yet.
- bcd-build in Mac Apps (this terminal, no VM): HENGE mode puts $HENGE_TOOLS/bin on PATH, finds tools with `command -v`, runs steps with Toolchain bash. New Toolkit/src/swiftc.c (copied to Toolchain/bin/swiftc): swift-frontend driver, whole-module -c or -typecheck, links with clang for arm64-apple-ios17.0 (tested: Foundation + @main binary runs; -typecheck reports errors). Toolchain python shutil.which patched (sandbox says X_OK no; mode bits trusted; original shutil.py.orig). bcd-fork catalog regenerated; step 5 passes. Later steps: see below.

## 101.158 — programs' run-loop waits (tl/loader/tl_tool.h)
- A program's main runs on a "tool" thread, not the app's main thread, so RunLoop.run(until:) and
  CFRunLoopRunInMode returned at once (no sources). Tests that wait for main-queue work (bcd step 7) failed.
- On tool threads only, NSRunLoop runUntilDate:/runMode:beforeDate:/run and the program's CFRunLoopRunInMode
  now wait out their time (10 ms naps, stop/kill honoured). Other threads are untouched. HENGE_TOOL_RUNLOOP=0 turns it off.
- Also first IPA with the trap catcher (HENGE_TOOL_TRAPS=0 turns it off). Built, not yet run.

## 101.160 — @MainActor code in Swift tools passes its isolation check
- A Swift tool's @MainActor code (MainActor.assumeIsolated, or a check from nonisolated code) asked ToolMainExecutor.checkIsolated, which had only Swift's default: a trap (bcd-build step 28, the live log server, exit 133).
- ios/Henge/ProjectTools.swift: ToolMainExecutor.checkIsolated now asks tl_tool_on_main() (tl/loader/tl_tool.h), true on the tool's own first thread, where its main-actor jobs run. On another thread it still traps, saying why.
- Also in this round (not the app): bcd-build drops -fsanitize flags (HENGE_SANITIZERS=1 keeps them) and skips checks that read private folders such as bcd-logs/ (HENGE_PRIVATE_CHECKS=1 runs them); bcd-runtimes/core_test.c looks names up without case; Toolkit swiftc passes -module-cache-path, -import-objc-header, -Xllvm, -resource-dir and -working-directory on with their values.

## 101.159 — Swift tools get their own CommandLine.arguments
- Swift tools run in Henge's process, and libswiftCore read Henge's own argv, so `CommandLine.arguments` was just the Henge path and `arguments[1]` trapped (bcd-build step 18, checkmp4).
- tl/loader/tl_tool.h now sends `$ss11CommandLineO4argcs5Int32VvgZ` and `$ss11CommandLineO9argumentsSaySSGvgZ` to the tool's own argc/argv. The [String] is built in ios/Henge/ToolSwiftArgs.swift.
- Also in this round (Toolkit, not the app): `$HENGE_TOOLS/bin/clang.cfg` and `clang++.cfg` link CoreFoundation and Security like Xcode's autolinking; the dsymutil stand-in; the bcd-build Swift-skip mode; the devtools ls-files fallback.
- 2026-11-26: 101.161: step 28 crash (BCD live-log check). @MainActor checkIsolated fataled off the tool's thread and Bun's handler ended Henge. Now: the app's main thread running a tool's main-queue block counts as main (tl_tool_on_main); elsewhere it warns once and goes on like Swift 5 on a Mac (HENGE_STRICT_MAINACTOR=1 keeps the fatal error); a trap on a system thread finds its run from the stack, and tool_as watches traps on worker threads, so a Swift fatal error ends the tool, not Henge.
- 2026-11-26: 101.162: Swift tools' readLine() and FileHandle.standardInput/Output/Error now use the tool's own 0-2 (its pipes) instead of the app's, which went to henge.log (bcd-build step 28, check-live-log-server.py: "Server exited during start"). readLine is answered by henge_tool_read_line (ProjectTools.swift); NSFileHandle's three class methods are swapped on tool threads (henge-tl-term.c, new tl_tool_std in tl_tool.h). HENGE_TOOL_STDIO=0 turns the FileHandle part off. A tool whose output is the callback (no descriptor) keeps the app's stdout/stderr handles; its stdin handle is /dev/null.
- 2026-11-26: 101.163: FileHandle.standardOutput etc. also find their tool when called from a dispatch queue's thread (by the calling code's image, as tool_run_of does), not only on the tool's own threads. Step 28 got past "start" but its reply, sent from the listener's queue, went to the terminal instead of the test's pipe. tl_tool_std now takes the caller address.
- 101.164: dprintf/vdprintf from a tool now go to the tool's own stdout/stderr like write() (tl_tool.h hooks _dprintf, _vdprintf). Fixes BCD build step 42 (check-dock-gdi-section: empty stderr). Built, not run until the user installs it.
- 101.165: access()/faccessat() from a tool answer X_OK from the file's mode bits when iOS refuses it (EPERM/EACCES) for a regular 755 file in the app folders (tl_tool.h tool_x_ok, new _faccessat hook). Fixes BCD build step 53 (check-bcd-host: build.sh is executable) and lets which()/os.access find Toolchain tools. Built, not run until the user installs it.
- 101.166: tools/phone-kit/sh.c (the fixed shell, Toolchain/bin-next): `mktemp` built in and honoring templates; `shift N` now shifts N (it always shifted 1, which broke FFmpeg configure's test_code/check_ld); `shift N` with too few arguments fails without shifting. A `cd` inside `$( )` or `( )` no longer leaks into the script (FFmpeg configure's `$(cd ...; pwd)` moved the whole configure into its source folder and wrote config.h there). New tools/phone-kit/mktemp.c (-d, -u, -q, -t, -p, templates). Tested in the CLI on BCD step 195.
- 101.167: gnulib's own posix_spawn (bison, m4, diffutils) forked, which a tool cannot do, so bison failed with "m4 subprocess failed: Function not implemented" (BCD build step 241). With HENGE_TOOL_GNULIB_SPAWN=1 (in the app's environment or the tool's own), each time a tool starts, its gl_posix_spawn_internal is pointed at Henge's spawn (tl_tool.h tool_gl_spawn: gnulib's file actions are copied to Henge's). Off unless set. Built, not run until the user installs it.
- 101.168: a tool's pthread_key_delete now drops the key from the run's own list (tl_tool.h tool_key_delete, new _pthread_key_delete hook). Python deletes its thread-state key at shutdown; Henge then deleted the same key number again when the run ended, after iOS had handed it to another Python copy, which wiped that copy's tstate mid-start (signal 11 in _PyUnicode_InitGlobalObjects; Claude Code's background git calls start python3 many times). Built, not run until the user installs it.
- 2026-11-30: 101.200: new Claude tab (ios/Henge/ClaudeTab.swift): lava-coloured hero, JIT / Claude found / running chips, a JIT-off warning with "Turn on JIT", and one Open Claude / Show Terminal button (disabled if another program already ran this launch). 101.201: same build with the app icon added by Shared/henge-appicon.py. Shared/Foundry-0.4.0-101.201-unsigned.ipa built, NOT yet run by the user; 101.199 is the fallback.
- 2026-11-30: 101.202/101.203: calmer Claude tab (title, status card with dots, solid Open Claude / Show Terminal button, outlined Send Screenshots, tips card; lava/glow removed). New ios/Henge/Screenshots.swift: PhotosPicker (up to 6) -> JPEG (long side 1568, 0.85) saved in Projects/Screenshots -> paths pasted into the terminal without return, so Claude Code reads them. Photo buttons also in the terminal title bar and key bar (MacTerminal.swift). Backups: old/ClaudeTab.swift.bak-101201, old/MacTerminal.swift.bak-101201. Shared/Foundry-0.4.0-101.203-unsigned.ipa (icon added, 101.202 -> 101.203) built, NOT yet run by the user; 101.201 is the fallback. henge-project.json now says 101.203, so the next build is 101.204.
- 2026-11-30: 101.204/101.205: file attachments (ios/Henge/Attachments.swift): FilePicker opens the Files picker (any type, several at once), copies each file to Projects/Attachments with a shell-safe name (-2, -3 if taken; pictures shrunk like screenshots), then types the paths into the terminal without return. Paperclip button in the terminal title bar and key bar, "Send Files" on the Claude tab, plus a Files tip. 101.205 = icon added. Shared/Foundry-0.4.0-101.205-unsigned.ipa built, NOT yet run by the user; 101.203 is the fallback.

## 101.206/101.207 (2026-11-30)
- File picker's Open button did nothing in 101.205 (SwiftUI .fileImporter; several in one screen conflict).
  Attachments.swift now uses UIKit DocPicker: UIDocumentPickerViewController(asCopy: true) shown from the top screen.
  Picker tmp copies are deleted after copying into Projects/Attachments. Verified by user 2026-11-30.
