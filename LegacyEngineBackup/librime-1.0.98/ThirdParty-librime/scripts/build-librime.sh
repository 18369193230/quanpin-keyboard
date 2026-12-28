#!/bin/bash
# Build the vendored librime fork (+octagram) as one merged static
# archive per slice. iOS mode (default, used by CI) produces
# build/librime.xcframework (iphoneos arm64 + simulator arm64);
# desktop mode produces build/desktop/librime.a for offline work
# and for verifying this script off a Mac.
#
# Dependencies are downloaded at pinned versions (the exact set the
# 2026-12-26 prototype定版 was measured with), sha256-verified, and
# built static: Boost 1.83.0 (headers + regex only), yaml-cpp 0.8.0,
# LevelDB 1.23, marisa-trie 0.3.1. No glog (ENABLE_LOGGING=OFF),
# no OpenCC (ENABLE_OPENCC=OFF, see PATCHES.md ios-trim).
set -euo pipefail

MODE="${1:-ios}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
WORK="$BUILD/work"
DL="$BUILD/downloads"
DEPLOYMENT_TARGET="16.0"
JOBS="$( (command -v nproc >/dev/null && nproc) || sysctl -n hw.ncpu || echo 4 )"

mkdir -p "$WORK" "$DL"

# name|url|sha256|extracted-dir
DEPS=(
  "boost_1_83_0.tar.gz|https://archives.boost.io/release/1.83.0/source/boost_1_83_0.tar.gz|c0685b68dd44cc46574cce86c4e17c0f611b15e195be9848dfd0769a0a207628|boost_1_83_0"
  "yaml-cpp-0.8.0.tar.gz|https://github.com/jbeder/yaml-cpp/archive/refs/tags/0.8.0.tar.gz|fbe74bbdcee21d656715688706da3c8becfd946d92cd44705cc6098bb23b3a16|yaml-cpp-0.8.0"
  "leveldb-1.23.tar.gz|https://github.com/google/leveldb/archive/refs/tags/1.23.tar.gz|9a37f8a6174f09bd622bc723b55881dc541cd50747cbd08831c2a82d620f6d76|leveldb-1.23"
  "marisa-trie-0.3.1.tar.gz|https://github.com/s-yata/marisa-trie/archive/refs/tags/v0.3.1.tar.gz|986ed5e2967435e3a3932a8c95980993ae5a196111e377721f0849cad4e807f3|marisa-trie-0.3.1"
)

sha256_of() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

fetch_deps() {
  local entry name url sha dir
  for entry in "${DEPS[@]}"; do
    IFS='|' read -r name url sha dir <<<"$entry"
    if [ ! -f "$DL/$name" ] || [ "$(sha256_of "$DL/$name")" != "$sha" ]; then
      echo "== download $name"
      curl -fsSL -o "$DL/$name.tmp" "$url"
      mv "$DL/$name.tmp" "$DL/$name"
    fi
    if [ "$(sha256_of "$DL/$name")" != "$sha" ]; then
      echo "sha256 mismatch: $name" >&2; exit 1
    fi
    if [ ! -d "$WORK/$dir" ]; then
      echo "== extract $name"
      tar -xzf "$DL/$name" -C "$WORK"
    fi
  done
}

# build_slice <slice-name> <sdk-or-empty>
# sdk: iphoneos | iphonesimulator | "" (desktop host)
build_slice() {
  local slice="$1" sdk="$2"
  local base="$WORK/$slice" prefix="$WORK/$slice/prefix"
  mkdir -p "$base" "$prefix/lib" "$prefix/include"
  local cmake_args=(
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$prefix"
    -DCMAKE_CXX_FLAGS="-Os -DBOOST_ALL_NO_LIB"
    -DCMAKE_C_FLAGS="-Os"
  )
  local cxx="c++" ar="ar"
  if [ -n "$sdk" ]; then
    cmake_args+=(
      -DCMAKE_SYSTEM_NAME=iOS
      -DCMAKE_OSX_SYSROOT="$sdk"
      -DCMAKE_OSX_ARCHITECTURES=arm64
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET"
    )
    cxx="xcrun --sdk $sdk clang++"
    ar="$(xcrun --sdk "$sdk" --find ar)"
  fi

  echo "== [$slice] yaml-cpp"
  cmake -S "$WORK/yaml-cpp-0.8.0" -B "$base/yaml-cpp" "${cmake_args[@]}" \
    -DYAML_BUILD_SHARED_LIBS=OFF -DYAML_CPP_BUILD_TOOLS=OFF \
    -DYAML_CPP_BUILD_TESTS=OFF -DYAML_CPP_FORMAT_SOURCE=OFF >/dev/null
  cmake --build "$base/yaml-cpp" -j"$JOBS" >/dev/null
  cmake --install "$base/yaml-cpp" >/dev/null

  echo "== [$slice] leveldb"
  cmake -S "$WORK/leveldb-1.23" -B "$base/leveldb" "${cmake_args[@]}" \
    -DLEVELDB_BUILD_TESTS=OFF -DLEVELDB_BUILD_BENCHMARKS=OFF \
    -DHAVE_SNAPPY=OFF -DHAVE_CRC32C=OFF -DHAVE_TCMALLOC=OFF >/dev/null
  cmake --build "$base/leveldb" -j"$JOBS" >/dev/null
  cmake --install "$base/leveldb" >/dev/null

  echo "== [$slice] marisa-trie"
  cmake -S "$WORK/marisa-trie-0.3.1" -B "$base/marisa" "${cmake_args[@]}" \
    -DBUILD_SHARED_LIBS=OFF -DENABLE_TOOLS=OFF >/dev/null
  cmake --build "$base/marisa" -j"$JOBS" >/dev/null
  cmake --install "$base/marisa" >/dev/null

  # Boost: headers straight from the tarball; only regex is compiled
  # (librime's sole compiled Boost component). Compiling its src/*.cc
  # directly avoids a b2 cross-compile; regex is self-contained.
  echo "== [$slice] boost regex"
  local boost_src="$WORK/boost_1_83_0" objdir="$base/boost-regex-obj"
  mkdir -p "$objdir"
  local min_flag=""
  if [ "$sdk" = "iphoneos" ]; then min_flag="-miphoneos-version-min=$DEPLOYMENT_TARGET"
  elif [ "$sdk" = "iphonesimulator" ]; then min_flag="-mios-simulator-version-min=$DEPLOYMENT_TARGET"; fi
  local src
  for src in "$boost_src"/libs/regex/src/*.cpp; do
    # shellcheck disable=SC2086
    $cxx -Os -std=c++17 -DBOOST_ALL_NO_LIB -I"$boost_src" \
      ${sdk:+-arch arm64} $min_flag \
      -c "$src" -o "$objdir/$(basename "$src" .cpp).o"
  done
  rm -f "$prefix/lib/libboost_regex.a"
  "$ar" rcs "$prefix/lib/libboost_regex.a" "$objdir"/*.o

  # Minimal Boost package config so librime's find_package(Boost)
  # resolves to this slice, never to a host/Homebrew Boost.
  local boost_cmake="$prefix/lib/cmake/Boost-1.83.0"
  mkdir -p "$boost_cmake"
  cat > "$boost_cmake/BoostConfig.cmake" <<EOF
set(Boost_FOUND TRUE)
set(Boost_VERSION "1.83.0")
set(Boost_INCLUDE_DIRS "$boost_src")
set(Boost_LIBRARY_DIRS "$prefix/lib")
set(Boost_LIBRARIES "$prefix/lib/libboost_regex.a")
set(Boost_REGEX_FOUND TRUE)
EOF
  cat > "$boost_cmake/BoostConfigVersion.cmake" <<'EOF'
set(PACKAGE_VERSION "1.83.0")
if(PACKAGE_FIND_VERSION VERSION_LESS_EQUAL PACKAGE_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
endif()
EOF

  echo "== [$slice] librime (+octagram, merged plugins)"
  cmake -S "$ROOT" -B "$base/librime" "${cmake_args[@]}" \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC=ON \
    -DBUILD_MERGED_PLUGINS=ON -DBUILD_SEPARATE_LIBS=OFF \
    -DBUILD_TEST=OFF -DBUILD_DATA=OFF -DBUILD_SAMPLE=OFF -DBUILD_TOOLS=OFF \
    -DENABLE_LOGGING=OFF -DENABLE_OPENCC=OFF \
    -DENABLE_EXTERNAL_PLUGINS=OFF \
    -DCMAKE_FIND_ROOT_PATH="$prefix" \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH \
    -DBoost_DIR="$boost_cmake" \
    -DYamlCpp_INCLUDE_PATH="$prefix/include" \
    -DYamlCpp_LIBRARY="$prefix/lib/libyaml-cpp.a" \
    -DLevelDb_INCLUDE_PATH="$prefix/include" \
    -DLevelDb_LIBRARY="$prefix/lib/libleveldb.a" \
    -DMarisa_INCLUDE_PATH="$prefix/include" \
    -DMarisa_LIBRARY="$prefix/lib/libmarisa.a"
  cmake --build "$base/librime" --target rime-static -j"$JOBS"

  # Merge librime + deps into a single archive so the Xcode project
  # links exactly one file per slice. Objects are renamed per input
  # archive to avoid basename collisions.
  echo "== [$slice] merge archive"
  local merge="$base/merge" out="$base/librime.a"
  rm -rf "$merge"; mkdir -p "$merge"
  local lib tag obj
  for lib in "$base/librime/lib/librime.a" \
             "$prefix/lib/libboost_regex.a" \
             "$prefix/lib/libyaml-cpp.a" \
             "$prefix/lib/libleveldb.a" \
             "$prefix/lib/libmarisa.a"; do
    tag="$(basename "$lib" .a)"
    mkdir -p "$merge/$tag"
    (cd "$merge/$tag" && "$ar" x "$lib")
    for obj in "$merge/$tag"/*.o; do
      mv "$obj" "$merge/${tag}__$(basename "$obj")"
    done
    rm -rf "$merge/$tag"  # ar leaves __.SYMDEF behind
  done
  rm -f "$out"
  "$ar" rcs "$out" "$merge"/*.o

  mkdir -p "$base/headers"
  cp "$ROOT/src/rime_api.h" "$ROOT/src/rime_api_deprecated.h" \
     "$ROOT/src/rime_api_stdbool.h" "$ROOT/src/rime_levers_api.h" \
     "$base/headers/"
  ls -la "$out"
}

fetch_deps

case "$MODE" in
  ios)
    build_slice iphoneos iphoneos
    build_slice iphonesimulator iphonesimulator
    rm -rf "$BUILD/librime.xcframework"
    xcodebuild -create-xcframework \
      -library "$WORK/iphoneos/librime.a" -headers "$WORK/iphoneos/headers" \
      -library "$WORK/iphonesimulator/librime.a" -headers "$WORK/iphonesimulator/headers" \
      -output "$BUILD/librime.xcframework"
    echo "== xcframework slices:"
    find "$BUILD/librime.xcframework" -name '*.a' -exec ls -la {} \;
    ;;
  desktop)
    build_slice desktop ""
    mkdir -p "$BUILD/desktop"
    cp "$WORK/desktop/librime.a" "$BUILD/desktop/librime.a"
    cp -R "$WORK/desktop/headers" "$BUILD/desktop/headers"
    echo "== desktop archive: $BUILD/desktop/librime.a"
    ;;
  *)
    echo "usage: $0 [ios|desktop]" >&2; exit 2 ;;
esac
