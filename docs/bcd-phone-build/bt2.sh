# Build m4, flex, bison from source into Toolchain/opt/<name> with the fixed shell (nbash). One job at a time.
# The Homebrew copies were broken here (m4: "read error" on any file; flex: needs a missing libintl;
# bison: fails through m4). Each old folder is moved to Toolchain/opt-old/<name>, never deleted.
C=${0%/Shared/*}  # the Documents folder, from where this script is (the app folder name changes on reinstall)
case $C in /*) ;; *) echo "bt2.sh: run it by its full path" >&2; exit 1;; esac
[ -d "$C/Projects/Toolchain" ] || { echo "bt2.sh: no Projects/Toolchain under $C" >&2; exit 1; }
T=$C/Projects/Toolchain
B=$C/Projects/BCD-Toolkit/b2
L=$C/Shared/bt2-log.txt
SH=$T/bin-next/nbash
PATH=$T/opt/m4/bin:$T/opt/flex/bin:$T/opt/bison/bin:$T/bin-next:$PATH
export PATH PATH_SEPARATOR=: CONFIG_SHELL=$SH SHELL=$SH
: > $L
# No configure test programs: they run inside Henge, and %n / out-of-memory / stack-overflow tests crash the app (2026-11-27).
# Each test program also uses up code region that is never given back.
one() { # name tarball check-command extra-configure-args
  n=$1; tb=$2; chk=$3; shift 3
  if [ -f $B/$n/ok ]; then echo "== $n already built from source" >> $L; return 0; fi
  rm -rf $B/$n; mkdir -p $B/$n/src $B/$n/build
  echo "== $n unpack" >> $L
  tar -xf $tb -C $B/$n/src >> $L 2>&1 || { echo "== failed $n unpack" >> $L; return 1; }
  if [ $n = flex ]; then
    python3 -I $C/Shared/bt2-patches/flex-nofork.py $B/flex/src/flex-2.6.4/src $C/Shared/bt2-patches/flex-nofork.c >> $L 2>&1 || { echo "== failed flex patch" >> $L; return 1; }
  fi
  if [ $n = bison ]; then
    python3 -I $C/Shared/bt2-patches/bison-nochdir.py $B/bison/src/bison-3.8.2 >> $L 2>&1 || { echo "== failed bison patch" >> $L; return 1; }
  fi
  cd $B/$n/build || return 1
  echo "== $n configure" >> $L
  # install-sh fails under the old Toolchain/bin/sh (skips "for d" loops), and under nbash inside make it hangs in its mkdir -p check. Plain mkdir -p works, so use that.
  ia=$(ls $B/$n/src/*/build-aux/install-sh $B/$n/src/*/install-sh 2>/dev/null | head -1)
  $SH $B/$n/src/*/configure --prefix=$T/opt/$n --disable-nls --disable-dependency-tracking MKDIR_P="mkdir -p" CC=cc CFLAGS="-O1 -w -I$T/stub-include" GREP=grep EGREP="grep -E" FGREP="grep -F" SED=sed ac_cv_path_GREP=grep ac_cv_path_EGREP="grep -E" ac_cv_path_FGREP="grep -F" ac_cv_path_SED=sed AWK=awk cross_compiling=yes gl_cv_func_printf_directive_n=no gl_cv_func_printf_enomem=no sv_cv_sigaltstack=no ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes "$@" >> $L 2>&1 || { echo "== failed $n configure" >> $L; return 1; }
  echo "== $n make" >> $L
  make -j1 >> $L 2>&1 || { echo "== failed $n make" >> $L; return 1; }
  if [ -d $T/opt/$n ] && [ ! -d $T/opt-old/$n ]; then mkdir -p $T/opt-old && mv $T/opt/$n $T/opt-old/$n; fi
  make install >> $L 2>&1 || { echo "== failed $n install" >> $L; return 1; }
  echo "== $n check" >> $L
  ( cd $B && eval "$chk" ) >> $L 2>&1 || { echo "== failed $n check" >> $L; return 1; }
  : > $B/$n/ok
  echo "== $n ok" >> $L
}
D=$C/Shared/henge-sources/tools
mkdir -p $B
printf 'define(`y'"'"',`ok'"'"')y\n' > $B/t.m4
printf '%%option noyywrap\n%%%%\n[0-9]+ { printf("N"); }\n%%%%\nint main(){return yylex();}\n' > $B/t.l
printf '%%token NUM\n%%%%\ne: e %s+%s NUM | NUM ;\n%%%%\n' "'" "'" > $B/t.y
one m4 $D/m4-1.4.19.tar.xz 'test "$($T/opt/m4/bin/m4 t.m4)" = ok' || exit 1
one flex $D/flex-2.6.4.tar.gz '$T/opt/flex/bin/flex -o t.c t.l && test -s t.c' M4=$T/opt/m4/bin/m4 LEX=: CC_FOR_BUILD=cc CPP_FOR_BUILD="cc -E" AR=$T/bin/ar RANLIB=$T/bin/ranlib || exit 1
one bison $D/bison-3.8.2.tar.xz 'rm -f t.tab.c; $T/opt/bison/bin/bison t.y && grep -q yyparse t.tab.c' M4=$T/opt/m4/bin/m4 AR=$T/bin/ar RANLIB=$T/bin/ranlib gl_cv_func_posix_spawn_works=yes gl_cv_func_posix_spawn_secure_exec=yes gl_cv_func_posix_spawnp_secure_exec=yes || exit 1
echo "== done" >> $L
