# Set DOCS to the Documents folder of your Foundry app first.
: "${DOCS:?set DOCS to your app Documents folder}"
# Setup-only meson run for Mesa 25.0.7 (OSMesa + Zink). No compiling.
export PYTHONPATH=$DOCS/toolchains/mesa-pytools/site
export PATH=$DOCS/Projects/Toolchain/bin:$DOCS/Projects/Toolchain/opt/bison/bin:$DOCS/Projects/Toolchain/opt/flex/bin:$DOCS/Projects/Toolchain/opt/m4/bin:$PATH
export NINJA=$DOCS/Projects/Toolchain/bin/ninja
$DOCS/Projects/Toolchain/bin/python3 -m mesonbuild.mesonmain setup $DOCS/Projects/bcd-fork/build/mesa-ios/obj $DOCS/toolchains/mesa-25.0.7 --cross-file $DOCS/Shared/mesa-henge-ios-arm64.cross \
 --buildtype=release -Db_ndebug=true --default-library=shared \
 -Dplatforms= -Dgallium-drivers=softpipe,zink -Dvulkan-drivers= -Dosmesa=true \
 -Dopengl=true -Dgles1=disabled -Dgles2=disabled \
 -Dglx=disabled -Degl=disabled -Dgbm=disabled -Dllvm=disabled \
 -Dshader-cache=enabled -Dshader-cache-default=true -Dshader-cache-max-size=256M -Dzlib=enabled \
 -Dxmlconfig=disabled -Dzstd=disabled -Dlibunwind=disabled -Dvalgrind=disabled -Dlmsensors=disabled \
 -Dexpat=disabled -Dbuild-tests=false -Dvideo-codecs= -Dmoltenvk-dir=$DOCS/toolchains/MoltenVK
echo "exit=$?"
