# Compare each object inside a .a library with the object files in a folder.
import sys, os
def members(path):
    d = open(path, 'rb').read()
    assert d[:8] == b'!<arch>\n', 'not an archive'
    p = 8; out = []
    while p + 60 <= len(d):
        h = d[p:p+60]; name = h[:16].decode().strip(); size = int(h[48:58]); p += 60
        body = d[p:p+size]
        if name.startswith('#1/'):
            n = int(name[3:]); name = body[:n].rstrip(b'\0').decode(); body = body[n:]
        out.append((name, body)); p += size + (size & 1)
    return out
lib, folder = sys.argv[1], sys.argv[2]
same = diff = missing = 0
for name, body in members(lib):
    if name.startswith('__.SYMDEF'): continue
    f = os.path.join(folder, name)
    if not os.path.exists(f): missing += 1; print('no file for', name); continue
    fb = open(f, 'rb').read()
    if body[:len(fb)] == fb and not body[len(fb):].strip(b'\0\n'): same += 1
    else: diff += 1; print('DIFFERENT', name, len(body), len(fb))
print('same', same, 'different', diff, 'no file', missing)
