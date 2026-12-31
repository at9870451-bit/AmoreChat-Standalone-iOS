#!/bin/sh
# Linux 测试机：C++17 + Mesa EGL、GLES 开发头及软件驱动。无网络，不读取用户存档。
set -eu
D=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ -d "$D/../../AmoreChat/PeachFarmCpp" ]; then
  CORE="$D/../../AmoreChat/PeachFarmCpp"
elif [ -d "$D/../../app/src/main/cpp/peachfarm" ]; then
  CORE="$D/../../app/src/main/cpp/peachfarm"
else
  CORE="$D/../core"
fi
CXX=${CXX:-c++}
OUT=$(mktemp -d "${TMPDIR:-/tmp}/av-test-XXXXXX")
echo "测试结果目录: $OUT"
cd "$OUT"
for file in farm_core farm_geometry farm_render_gl;do
 "$CXX" -std=c++17 -O1 -Wall -Wextra -I"$CORE" -c "$CORE/$file.cpp" -o "$file.o"
done
for test in sim/sim camera offscreen; do
 "$CXX" -std=c++17 -O1 -I"$CORE" "$D/$test.cpp" farm_core.o farm_geometry.o farm_render_gl.o -lGLESv2 -lEGL -o "${test##*/}"
done
./sim
./camera
export LP_NUM_THREADS=2 EGL_PLATFORM=surfaceless LIBGL_ALWAYS_SOFTWARE=1
mkdir es3 es2
(cd es3 && ../offscreen 1344 3)
(cd es2 && MESA_GLES_VERSION_OVERRIDE=2.0 ../offscreen 672 2 quick)
# RGBA8，左下原点。例：ffmpeg -f rawvideo -pixel_format rgba -video_size 1344x621 -i es3/vista.rgba -vf vflip -frames:v 1 vista.png
