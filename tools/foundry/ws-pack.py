# Phone stand-in for the last stage of build/wineserver/build.sh (step 412):
# take the base objects, swap in the patched ones, rename the 12 clashing
# names (same as llvm-objcopy --redefine-sym _X=_ws_X), and write them to a folder.
import sys, os, struct, shutil
obj, out = sys.argv[1], sys.argv[2]
REPL = """wine_log_ios:wine_log_ios request_ios:request main_ios:main mach_ios:mach unicode_ios:unicode
fd_ios:fd process_ios:process wineserver_ios_kill:wineserver_ios_kill window:window user:user class:class
region:region queue:queue mapping:mapping luajit_compat:luajit_compat winstation:winstation thread:thread
sock:sock object:object async:async event:event semaphore:semaphore handle:handle inproc_sync:inproc_sync
hidpad_ios:hidpad_ios hidparse_ios:hidparse_ios storage_device_ios:storage_device_ios""".split()
COLL = """alloc_user_handle free_user_handle get_virtual_screen_rect destroy_thread_windows get_window_thread
is_desktop_class is_message_class is_window_visible mirror_region send_notify_message shared_session
user_shared_data""".split()
ren = {('_' + s).encode(): ('_ws_' + s).encode() for s in COLL}

def rename(path):
    d = bytearray(open(path, 'rb').read())
    magic, cpu, sub, ftype, ncmds, sizecmds, flags, _ = struct.unpack_from('<8I', d, 0)
    assert magic == 0xfeedfacf and ftype == 1, path + ': not a 64-bit object file'
    p = 32; sym = None
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<2I', d, p)
        if cmd == 2: sym = p
        p += size
    if sym is None: return 0
    symoff, nsyms, stroff, strsize = struct.unpack_from('<4I', d, sym + 8)
    assert stroff + strsize == len(d), path + ': name table is not at the end of the file'
    added = {}; n = 0
    for i in range(nsyms):
        e = symoff + 16 * i
        strx = struct.unpack_from('<I', d, e)[0]
        if d[e + 4] & 0xe0: continue            # debug entry
        end = d.index(b'\0', stroff + strx)
        name = bytes(d[stroff + strx:end])
        if name in ren:
            if name not in added:
                added[name] = len(d) - stroff; d += ren[name] + b'\0'
            struct.pack_into('<I', d, e, added[name]); n += 1
    while (len(d) - stroff) % 8: d += b'\0'
    struct.pack_into('<I', d, sym + 20, len(d) - stroff)
    open(path, 'wb').write(d)
    return n

names = {f[:-2] for f in os.listdir(os.path.join(obj, 'base')) if f.endswith('.o')}
src = {n: os.path.join(obj, 'base', n + '.o') for n in names}
for r in REPL:
    new, old = r.split(':')
    f = os.path.join(obj, new + '.o')
    assert os.path.exists(f), 'patched object missing: ' + new
    src.pop(old, None); src.pop(new, None); src[new] = f
if os.path.exists(out): shutil.rmtree(out)
os.makedirs(out)
total = 0
for n in sorted(src):
    dst = os.path.join(out, n + '.o'); shutil.copyfile(src[n], dst); total += rename(dst)
print('objects', len(src), 'names changed', total)
