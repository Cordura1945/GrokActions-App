#!/bin/sh
# Builds GNU make 4.4.1 on the phone without configure.
# Usage: build.sh <unpacked make-4.4.1 dir> <output path>
# Patches: reap children (and the $(shell ...) program) with waitpid(pid),
# since wait()/SIGCHLD don't work for spawned programs here; wake the
# jobserver every 10 ms; let posix_spawnp find built-in tools (mkdir, sh)
# that have no file on disk, including the sh fallback for scripts.
# exec isn't allowed here, so when make has remade an included makefile:
# with HENGE_MAKE_RESTART_EXIT=1 (top-level make only) it exits with 3 and
# the caller starts it again with MAKE_RESTARTS set (a make waiting on make
# hangs Henge); without it, it spawns the new make and passes on its status.
set -e
K=$(cd "$(dirname "$0")" && pwd); D=$1; OUT=$2; CC=${CC:-cc}
cd "$D"
mkdir -p hinc obj
cp "$K/config.h" src/config.h; cp "$K/ar.h" hinc/ar.h
cp lib/glob.in.h lib/glob.h; cp lib/fnmatch.in.h lib/fnmatch.h
[ -f src/job.c.orig ] || patch -p0 -b -z .orig < "$K/henge.patch"
CF='-w -O1 -DHAVE_CONFIG_H -DLIBDIR="/usr/local/lib" -DLOCALEDIR="/usr/local/share/locale" -DINCLUDEDIR="/usr/local/include" -Isrc -Ilib -Ihinc'
for f in src/*.c lib/glob.c lib/fnmatch.c lib/concat-filename.c lib/findprog-in.c; do
  case $f in *vms*|*w32*|*amiga*|*remote-cstms.c|*getloadavg.c) continue;; esac
  x=; [ "$f" = lib/findprog-in.c ] && x=-Deaccess=access
  $CC $CF $x -c "$f" -o "obj/$(basename "$f" .c).o"
done
$CC -o "$OUT" obj/*.o
echo "built $OUT"
