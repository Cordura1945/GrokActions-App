# henge-build-env.sh - settings every build inside Henge needs.
# Use it from a build script with:   . /path/to/Toolchain/henge-build-env.sh
# Run build scripts as "nbash script.sh", not by their path (a #! script goes to the built-in shell).
# Read HENGE-BUILD-NOTES.md next to this file for why each line is here.

HT="${HENGE_TOOLCHAIN:-$HOME/Documents/Projects/Toolchain}"
# If your Toolchain is somewhere else, set HENGE_TOOLCHAIN to its full path before this line.
export HENGE_TOOLCHAIN="$HT"

# Tools: Toolchain/bin first, then the opt tools (bison, m4, flex, llvm, pkgconf, sysctl stand-in).
for d in standins pkgconf llvm flex m4 bison; do PATH="$HT/opt/$d/bin:$PATH"; done
PATH="$HT/bin:$PATH"
export PATH
export BISON_PKGDATADIR="$HT/opt/bison/share/bison"
export M4="$HT/opt/m4/bin/m4"
export HENGE_TOOL_GNULIB_SPAWN=1

# Shell and make: only gnumake (by full path, one job) and nbash are safe. bin-next/make crashes Henge.
export NBASH="$HT/bin-next/nbash"
export CONFIG_SHELL="$NBASH"
export MAKE="$HT/bin-next/gnumake"
export JOBS=1                      # there is no getconf; never run make with -j
henge_make() { "$MAKE" -j1 SHELL="$NBASH" "$@"; }

# Text tools: configure's own search for these runs test programs, so name them up front.
export GREP=grep EGREP='grep -E' FGREP='grep -F' SED=sed AWK=awk EGREP_TRADITIONAL='grep -E'

# install / mkdir -p: the real install is in bin-next.
export INSTALL="$HT/bin-next/install -c"
export ac_cv_path_install="$HT/bin-next/install -c"
export MKDIR_P="mkdir -p"           # install-sh hangs under nbash inside make; plain mkdir -p works

# configure must not run test programs (they crash Henge and use up code space). These answers stop it:
export cross_compiling=yes ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes
export ac_cv_path_GREP=grep ac_cv_path_EGREP='grep -E' ac_cv_path_FGREP='grep -F' ac_cv_path_SED=sed
export CC=cc CFLAGS="-O1 -w -I$HT/stub-include" PATH_SEPARATOR=: SHELL="$NBASH"
export gl_cv_func_printf_directive_n=no gl_cv_func_printf_enomem=no sv_cv_sigaltstack=no

# Swift: a trap would kill the terminal, so make traps soft.
export SWIFTC_SOFT_TRAPS=1
