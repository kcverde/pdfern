#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/toolchain
cd .build/toolchain
if ! command -v cmake >/dev/null; then
  if [[ ! -x cmake/cmake/data/bin/cmake ]]; then
    uv pip install --target "$PWD/cmake" 'cmake==3.31.6'
  fi
  export PATH="$PWD/cmake/cmake/data/bin:$PATH"
fi
fetch_source() {
  local name="$1" url="$2" hash="$3"
  [[ -f "$name.tar.gz" ]] || curl --fail --location --retry 2 "$url" -o "$name.tar.gz"
  echo "$hash  $name.tar.gz" | shasum -a 256 -c -
  tar xzf "$name.tar.gz"
}
fetch_source qpdf https://github.com/qpdf/qpdf/releases/download/v12.4.3/qpdf-12.4.3.tar.gz c65364f01a47bdbbe3347288fcb47974138192b780827ef815fc677429733563
fetch_source jpeg https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.2.2/libjpeg-turbo-3.2.2.tar.gz 6d47c2b56790451c118a7a5d6a905c7a0f0ca51ba7adeaf5321f576d95ed385a
export MACOSX_DEPLOYMENT_TARGET=14.0
for cpu in arm64 x86_64; do
  cmake -S libjpeg-turbo-3.2.2 -B "jpeg-$cpu" -DCMAKE_OSX_ARCHITECTURES="$cpu" \
    -DCMAKE_BUILD_TYPE=Release -DENABLE_SHARED=OFF -DWITH_SIMD=OFF -DWITH_TURBOJPEG=OFF
  cmake --build "jpeg-$cpu" --target jpeg-static -j 6
done
lipo -create jpeg-{arm64,x86_64}/libjpeg.a -output libjpeg.a
mkdir -p include
cp libjpeg-turbo-3.2.2/src/*.h jpeg-arm64/jconfig.h include/
export PKG_CONFIG_LIBDIR="$PWD/no-pkgconfig"
cmake -S qpdf-12.4.3 -B qpdf-build '-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64' \
  -DCMAKE_BUILD_TYPE=Release -DUSE_IMPLICIT_CRYPTO=OFF -DREQUIRE_CRYPTO_NATIVE=ON \
  -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DPKG_CONFIG_EXECUTABLE=PKG_CONFIG_EXECUTABLE-NOTFOUND \
  -DLIBJPEG_LIB_PATH="$PWD/libjpeg.a" -DLIBJPEG_H_PATH="$PWD/include"
cmake --build qpdf-build --target libqpdf -j 6
cp qpdf-build/libqpdf/libqpdf.a .
lipo -archs libqpdf.a
