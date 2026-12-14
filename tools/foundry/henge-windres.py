#!/usr/bin/env python3
# henge-windres.py REAL_WINDRES CLANG [windres arguments...]
# In Henge a tool cannot start another tool by itself, so llvm-windres fails when it tries to run the C preprocessor
# ("Preprocessing failed: posix_spawn failed"). This does the two halves as two separate runs: clang -E first, then
# windres --no-preprocess on the result. The object that comes out is the same. Used by bcd-build's .henge.sh copies.
import os, subprocess, sys

def main():
    real, cc, args = sys.argv[1], sys.argv[2], sys.argv[3:]
    valued = {'-i': 'in', '--input': 'in', '-o': 'out', '--output': 'out', '-I': 'cpp', '--include-dir': 'cpp',
              '-D': 'cpp', '--define': 'cpp', '-U': 'cpp', '--undefine': 'cpp', '-J': 'fmt', '--input-format': 'fmt',
              '-O': '', '--output-format': '', '-F': '', '--target': '', '-c': '', '--codepage': '', '-l': '', '--language': ''}
    short = {'--include-dir': '-I', '--define': '-D', '--undefine': '-U'}
    cpp, pos, infmt, src, out, i = [], [], None, None, None, 0
    while i < len(args):
        a = args[i]
        key, val, n = a, None, 1
        if a.startswith('--') and '=' in a: key, val = a.split('=', 1)
        elif a in valued and i + 1 < len(args): val, n = args[i + 1], 2
        elif len(a) > 2 and a[:2] in ('-I', '-D', '-U', '-i', '-o', '-J', '-O', '-F', '-c', '-l') and not a.startswith('--'): key, val = a[:2], a[2:]
        kind = valued.get(key)
        if kind is None:
            if not a.startswith('-'): pos.append(i)
        elif kind == 'in': src = (i, n, key, val)
        elif kind == 'out': out = val
        elif kind == 'cpp': cpp += [short.get(key, key), val]
        elif kind == 'fmt': infmt = val
        i += n
    if src is None and pos: src = (pos[0], 1, None, args[pos[0]]); pos = pos[1:]
    if out is None and pos: out = args[pos[0]]
    if src is None or (infmt or 'rc').lower() != 'rc' or '--no-preprocess' in args:
        return subprocess.call([real] + args)
    path = src[3]
    ccv = [cc]
    try:
        with open(cc, 'rb') as fh: script = fh.read(2) == b'#!'
    except OSError: script = False
    if script:  # the mingw clang names are shell scripts; python cannot start a script directly here
        ccv = [os.environ.get('HENGE_WINDRES_SH') or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(sys.executable))), 'bin-next', 'nbash'), cc]
    tmp = (out or path) + '.henge-pp.rc'
    try:
        rc = subprocess.call(ccv + ['-E', '-xc', '-DRC_INVOKED'] + cpp + [path, '-o', tmp])
        if rc: return rc
        new = list(args)
        new[src[0]:src[0] + src[1]] = ['-i', tmp] if src[2] else [tmp]
        return subprocess.call([real, '--no-preprocess', '-I', os.path.dirname(os.path.abspath(path))] + new)
    finally:
        try: os.remove(tmp)
        except OSError: pass

sys.exit(main())
