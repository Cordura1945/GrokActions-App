# Set DOCS to the Documents folder of your Foundry app first.
: "${DOCS:?set DOCS to your app Documents folder}"
# Mesa 25.0.7 compile, one job.
export PYTHONPATH=$DOCS/toolchains/mesa-pytools/site
export PATH=$DOCS/Projects/Toolchain/bin:$DOCS/Projects/Toolchain/opt/bison/bin:$DOCS/Projects/Toolchain/opt/flex/bin:$DOCS/Projects/Toolchain/opt/m4/bin:$PATH
# bison has an old app folder baked in; point it at the current one.
export BISON_PKGDATADIR=$DOCS/Projects/Toolchain/opt/bison/share/bison
export M4=$DOCS/Projects/Toolchain/opt/m4/bin/m4
$DOCS/Projects/Toolchain/bin/ninja -C $DOCS/Projects/bcd-fork/build/mesa-ios/obj -j1
echo "exit=$?"
