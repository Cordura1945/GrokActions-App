# Run a bcd check script with llvm-readobj replaced by an in-process stand-in.
# Henge's code region is full, so llvm-readobj (libLLVM) returns 127; llvm-objdump still runs.
# Stand-in covers: --file-headers (Machine, ImageBase) and --coff-exports (Name, Ordinal, RVA, ForwardedTo).
# A child `python3 some.py` started by the check is run in-process too, so it gets the stand-in.
# usage: python3 -I readobj_shim.py <script.py> [args...]
import io, os, re, runpy, struct, subprocess, sys, contextlib, shutil

REAL_RUN = subprocess.run
MACH = {"coff-arm64ec": "IMAGE_FILE_MACHINE_ARM64EC", "coff-arm64x": "IMAGE_FILE_MACHINE_ARM64X",
        "coff-arm64": "IMAGE_FILE_MACHINE_ARM64", "coff-x86-64": "IMAGE_FILE_MACHINE_AMD64",
        "coff-i386": "IMAGE_FILE_MACHINE_I386"}


def objdump_for(tool):
    d = os.path.dirname(tool)
    c = os.path.join(d, "llvm-objdump")
    return c if os.path.isfile(c) else shutil.which("llvm-objdump")


def pe(d):
    e = struct.unpack_from("<I", d, 0x3c)[0]
    assert d[e:e + 4] == b"PE\0\0"
    nsec, = struct.unpack_from("<H", d, e + 6)
    optsz, = struct.unpack_from("<H", d, e + 20)
    o = e + 24
    magic, = struct.unpack_from("<H", d, o)
    if magic == 0x20b:
        base, = struct.unpack_from("<Q", d, o + 24); dd = o + 112
    else:
        base, = struct.unpack_from("<I", d, o + 28); dd = o + 96
    exp_rva, exp_sz = struct.unpack_from("<II", d, dd)
    secs = []
    for i in range(nsec):
        s = o + optsz + 40 * i
        vs, va, rs, rp = struct.unpack_from("<IIII", d, s + 8)
        secs.append((va, max(vs, rs), rp))
    def off(rva):
        for va, sz, rp in secs:
            if va <= rva < va + sz:
                return rva - va + rp
        return None
    return base, exp_rva, exp_sz, off


def cstr(d, o):
    return d[o:d.index(b"\0", o)].decode("latin-1")


def file_headers(path, tool):
    d = open(path, "rb").read()
    base = pe(d)[0]
    out = REAL_RUN([objdump_for(tool), "-f", path], capture_output=True, text=True).stdout
    m = re.search(r"file format (\S+)", out)
    mach = MACH.get(m.group(1) if m else "", "IMAGE_FILE_MACHINE_UNKNOWN")
    return "File: %s\nFormat: COFF\nImageFileHeader {\n  Machine: %s\n}\nImageOptionalHeader {\n  ImageBase: 0x%X\n}\n" % (path, mach, base)


def coff_exports(path):
    d = open(path, "rb").read()
    base, erva, esz, off = pe(d)
    if not erva:
        return "File: %s\n" % path
    eo = off(erva)
    obase, nfun, nnam, afun, anam, aord = struct.unpack_from("<IIIIII", d, eo + 16)
    funcs = struct.unpack_from("<%dI" % nfun, d, off(afun)) if nfun else ()
    names = {}
    if nnam:
        np_ = struct.unpack_from("<%dI" % nnam, d, off(anam))
        no = struct.unpack_from("<%dH" % nnam, d, off(aord))
        for p, i in zip(np_, no):
            names[i] = cstr(d, off(p))
    lines = ["File: %s" % path]
    for i, rva in enumerate(funcs):
        if rva == 0:
            continue
        lines.append("Export {")
        lines.append("  Ordinal: %d" % (obase + i))
        lines.append("  Name: %s" % names.get(i, ""))
        if erva <= rva < erva + esz:
            lines.append("  ForwardedTo: %s" % cstr(d, off(rva)))
        else:
            lines.append("  RVA: 0x%X" % rva)
        lines.append("}")
    return "\n".join(lines) + "\n"


def fake_run(args, *a, **kw):
    args = list(args) if not isinstance(args, str) else args
    if isinstance(args, list) and args and os.path.basename(str(args[0])) == "llvm-readobj":
        opt, path = args[1], args[2]
        try:
            text = file_headers(path, str(args[0])) if opt == "--file-headers" else coff_exports(path) if opt == "--coff-exports" else None
        except Exception as e:
            return subprocess.CompletedProcess(args, 1, "", "readobj stand-in: %r\n" % e)
        if text is None:
            return subprocess.CompletedProcess(args, 1, "", "readobj stand-in: unsupported %s\n" % opt)
        if not kw.get("text") and not kw.get("universal_newlines"):
            text = text.encode()
        return subprocess.CompletedProcess(args, 0, text, "" if kw.get("text") else b"")
    if isinstance(args, list) and len(args) > 1 and args[0] == sys.executable and str(args[1]).endswith(".py"):
        o, e = io.StringIO(), io.StringIO()
        old_argv, old_env = sys.argv, dict(os.environ)
        if kw.get("env"):
            os.environ.clear(); os.environ.update(kw["env"])
        sys.argv = [str(x) for x in args[1:]]
        rc = 0
        try:
            with contextlib.redirect_stdout(o), contextlib.redirect_stderr(e):
                runpy.run_path(sys.argv[0], run_name="__main__")
        except SystemExit as x:
            if isinstance(x.code, str):
                e.write(x.code + "\n"); rc = 1
            else:
                rc = x.code or 0
        finally:
            sys.argv = old_argv; os.environ.clear(); os.environ.update(old_env)
        return subprocess.CompletedProcess(args, rc, o.getvalue(), e.getvalue())
    return REAL_RUN(args, *a, **kw)


subprocess.run = fake_run
if __name__ == "__main__":
    script = sys.argv[1]
    sys.argv = sys.argv[1:]
    sys.path.insert(0, os.path.dirname(os.path.abspath(script)))
    runpy.run_path(script, run_name="__main__")
