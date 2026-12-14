# Set DOCS to the Documents folder of your Foundry app first.
: "${DOCS:?set DOCS to your app Documents folder}"
# Setup-only cmake run for MoltenVK (iPhone), no compiling of MoltenVK itself.
export CPM_SOURCE_CACHE=$DOCS/toolchains/MoltenVK-cpm-cache
$DOCS/Projects/Toolchain/bin/cmake -G Ninja -S $DOCS/toolchains/MoltenVK -B $DOCS/toolchains/MoltenVK-build \
 -DCMAKE_TOOLCHAIN_FILE=$DOCS/Projects/Toolchain/henge.cmake -DCMAKE_BUILD_TYPE=Release \
 -DCMAKE_OBJC_COMPILER=$DOCS/Projects/Toolchain/bin/clang -DCMAKE_OBJCXX_COMPILER=$DOCS/Projects/Toolchain/bin/clang++ \
 -DMOLTEN_VK_WITH_CCACHE=OFF -DGIT_EXECUTABLE=$DOCS/Projects/Toolchain/bin/python3 \
 -DAPPKIT_LIBRARY=$DOCS/Projects/Toolchain/sdk/iPhoneOS.sdk/System/Library/Frameworks/UIKit.framework \
 -DCPM_SPIRV-Cross_SOURCE=$DOCS/toolchains/MoltenVK/External/SPIRV-Cross \
 -DCPM_SPIRV-Tools_SOURCE=$DOCS/toolchains/MoltenVK/External/SPIRV-Tools \
 -DCPM_SPIRV-Headers_SOURCE=$DOCS/toolchains/MoltenVK/External/SPIRV-Tools/external/spirv-headers \
 -DCPM_Vulkan-Headers_SOURCE=$DOCS/toolchains/MoltenVK/External/Vulkan-Headers \
 -DCPM_cereal_SOURCE=$DOCS/toolchains/MoltenVK/External/cereal \
 -DSPIRV_SKIP_TESTS=ON -DSPIRV_SKIP_EXECUTABLES=ON -DSPIRV_WERROR=OFF \
 -DBUILD_TESTS=OFF -DBUILD_TESTING=OFF -DJUST_INSTALL_CEREAL=ON \
 "-DCMAKE_SHARED_LINKER_FLAGS=-framework CoreGraphics"
echo "exit=$?"
