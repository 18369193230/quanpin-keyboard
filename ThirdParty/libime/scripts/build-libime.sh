#!/bin/bash
# Build vendored libime 1.1.18 (+ fcitx-utils
# subset + kenlm + zstd subset + bridge shell) as
# one merged static archive per slice. iOS mode
# (default, used by CI) produces
# build/libime.xcframework (iphoneos arm64 +
# simulator arm64); desktop mode produces
# build/desktop/libime.a for offline verification
# of this script and the bridge off a Mac.
#
# Source subset and flags are the measured
# prototype's (docs/ENGINE-LIBIME-PROTOTYPE.md):
# C++20, KENLM_MAX_ORDER=3, Boost 1.83 headers +
# iostreams (3 files), zstd common/compress/
# decompress/dictBuilder. Boost is downloaded at
# the pinned version, sha256-verified, same
# tarball the librime build used.
set -euo pipefail

MODE="${1:-ios}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
WORK="$BUILD/work"
DL="$BUILD/downloads"
# 16.3: fcitx-utils uses std::format; libc++
# floating-point formatter needs to_chars
# (iOS 16.3+). App deployment target matches.
DEPLOYMENT_TARGET="16.3"
JOBS="$( (command -v nproc >/dev/null && nproc) || sysctl -n hw.ncpu || echo 4 )"

mkdir -p "$WORK" "$DL"

BOOST_TARBALL="boost_1_83_0.tar.gz"
BOOST_URL="https://archives.boost.io/release/1.83.0/source/boost_1_83_0.tar.gz"
BOOST_SHA="c0685b68dd44cc46574cce86c4e17c0f611b15e195be9848dfd0769a0a207628"

sha256_of() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

fetch_boost() {
  if [ ! -f "$DL/$BOOST_TARBALL" ] || \
     [ "$(sha256_of "$DL/$BOOST_TARBALL")" != "$BOOST_SHA" ]; then
    echo "== download $BOOST_TARBALL"
    curl -fsSL -o "$DL/$BOOST_TARBALL.tmp" "$BOOST_URL"
    mv "$DL/$BOOST_TARBALL.tmp" "$DL/$BOOST_TARBALL"
  fi
  if [ "$(sha256_of "$DL/$BOOST_TARBALL")" != "$BOOST_SHA" ]; then
    echo "sha256 mismatch: $BOOST_TARBALL" >&2; exit 1
  fi
  if [ ! -d "$WORK/boost_1_83_0" ]; then
    echo "== extract boost (headers + iostreams)"
    mkdir -p "$WORK/boost_1_83_0"
    tar -xzf "$DL/$BOOST_TARBALL" -C "$WORK/boost_1_83_0" \
      --strip-components=1 \
      boost_1_83_0/boost boost_1_83_0/libs/iostreams/src
  fi
}

# Generated headers the upstream CMake would emit:
# export macros (static build: empty) and the
# fcitx config.h install paths (unused on iOS,
# standardpaths only needs them to compile).
gen_headers() {
  local gen="$WORK/gen"
  mkdir -p "$gen/libime/core" "$gen/libime/pinyin" \
           "$gen/fcitx-utils"
  local n up
  for n in core pinyin; do
    up=$(echo "$n" | tr a-z A-Z)
    cat > "$gen/libime/$n/libime${n}_export.h" <<EOF
#pragma once
#define LIBIME${up}_EXPORT
#define LIBIME${up}_NO_EXPORT
#define LIBIME${up}_DEPRECATED
#define LIBIME${up}_DEPRECATED_EXPORT
#define LIBIME${up}_DEPRECATED_NO_EXPORT
EOF
  done
  cat > "$gen/config.h" <<'EOF'
#pragma once
#define FCITX_INSTALL_PKGDATADIR "/tmp"
#define FCITX_INSTALL_LIBDATADIR "/tmp"
#define FCITX_INSTALL_ADDONDIR "/tmp"
#define FCITX_INSTALL_DATADIR "/tmp"
#define FCITX_INSTALL_LOCALEDIR "/tmp"
#define LIBIME_INSTALL_PKGDATADIR "/tmp"
#define LIBIME_INSTALL_LIBDATADIR "/tmp"
#define FCITX_INSTALL_BINDIR "/tmp"
#define FCITX_INSTALL_LIBEXECDIR "/tmp"
#define FCITX_INSTALL_LIBDIR "/tmp"
#define FCITX_INSTALL_SYSCONFDIR "/tmp"
#define FCITX_INSTALL_CMAKECONFIG_DIR "/tmp"
#define FCITX_INSTALL_INCLUDEDIR "/tmp"
#define FCITX_INSTALL_MODULE_HEADER_DIR "/tmp"
#define FCITX_INSTALL_PREFIX "/tmp"
#define FCITX_VERSION "5.1.20"
EOF
  cp "$gen/config.h" "$gen/fcitx-utils/config.h"
  # iOS has no gettext/libproc. Identity stubs:
  # translations stay in the source language
  # (the app ships no fcitx locale catalogs);
  # kenlm usage.cc includes libproc.h but calls
  # nothing from it.
  if [ "$MODE" = "ios" ]; then
  cat > "$gen/libintl.h" <<'STUBEOF'
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
static inline char *gettext(const char *s) {
    return (char *)s;
}
static inline char *dgettext(const char *d,
                              const char *s) {
    (void)d; return (char *)s;
}
static inline char *bindtextdomain(const char *d,
                                   const char *dir) {
    (void)d; return (char *)dir;
}
static inline char *bind_textdomain_codeset(
    const char *d, const char *c) {
    (void)d; return (char *)c;
}
static inline char *textdomain(const char *d) {
    return (char *)d;
}
static inline char *dcgettext(const char *d,
                              const char *s, int c) {
    (void)d; (void)c; return (char *)s;
}
static inline char *ngettext(const char *s,
                             const char *p,
                             unsigned long n) {
    return (char *)(n == 1 ? s : p);
}
static inline char *dngettext(const char *d,
                              const char *s,
                              const char *p,
                              unsigned long n) {
    (void)d; return (char *)(n == 1 ? s : p);
}
#ifdef __cplusplus
}
#endif
STUBEOF
  cat > "$gen/libproc.h" <<'STUBEOF'
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
static inline int proc_name(int pid, void *buf,
                            unsigned int size) {
    (void)pid; (void)buf; (void)size; return 0;
}
#ifdef __cplusplus
}
#endif
STUBEOF
  else
    rm -f "$gen/libintl.h" "$gen/libproc.h"
  fi
  cat > "$gen/fcitx-utils/fcitxutils_export.h" <<'EOF'
#pragma once
#define FCITXUTILS_EXPORT
#define FCITXUTILS_NO_EXPORT
#define FCITXUTILS_DEPRECATED
#define FCITXUTILS_DEPRECATED_EXPORT
#define FCITXUTILS_DEPRECATED_NO_EXPORT
EOF
}

# build_slice <slice-name> <sdk-or-empty> [arch]
build_slice() {
  local slice="$1" sdk="$2" arch="${3:-arm64}"
  local base="$WORK/$slice" objdir="$WORK/$slice/obj"
  mkdir -p "$objdir"
  local cxx="c++" cc="cc" ar="ar"
  local arch_flags=() min_flag=""
  if [ -n "$sdk" ]; then
    cxx="xcrun --sdk $sdk clang++"
    cc="xcrun --sdk $sdk clang"
    ar="$(xcrun --sdk "$sdk" --find ar)"
    arch_flags=(-arch "$arch")
    if [ "$sdk" = "iphoneos" ]; then
      min_flag="-miphoneos-version-min=$DEPLOYMENT_TARGET"
    else
      min_flag="-mios-simulator-version-min=$DEPLOYMENT_TARGET"
    fi
  fi
  local inc=(
    -I"$WORK/gen"
    -I"$ROOT/src"
    -I"$ROOT/src/libime/core/kenlm"
    -I"$WORK/boost_1_83_0"
    -I"$ROOT/zstd"
    -I"$ROOT/bridge"
  )
  local cxxflags=(
    -include sys/wait.h -std=c++20 -O2 -DNDEBUG
    -DKENLM_MAX_ORDER=3 -DHAVE_CLOCKGETTIME
    -DBOOST_ALL_NO_LIB -w
    -D_LIBCPP_ENABLE_CXX17_REMOVED_UNARY_BINARY_FUNCTION
    "${arch_flags[@]}" $min_flag
  )
  # ZSTD_DISABLE_ASM: the amd64 .S is not in the
  # subset and arm64 never uses it; dictionary
  # decompression speed is not on the key path.
  local cflags=(-O2 -DNDEBUG -DZSTD_DISABLE_ASM=1 -w
                "${arch_flags[@]}" $min_flag)

  # Source list: exactly the prototype subset.
  local sources=()
  local f
  for f in "$ROOT"/zstd/common/*.c \
           "$ROOT"/zstd/compress/*.c \
           "$ROOT"/zstd/decompress/*.c \
           "$ROOT"/zstd/dictBuilder/*.c; do
    sources+=("$f")
  done
  for f in file_descriptor mapped_file zlib; do
    sources+=("$WORK/boost_1_83_0/libs/iostreams/src/$f.cpp")
  done
  for f in connectableobject cutf8 element environ \
           fdstreambuf fs inputbuffer key keydata \
           log mappedbuffer misc semver standardpath \
           standardpaths standardpaths_p_unix \
           stringutils unixfd utf8 i18n i18nstring \
           color library; do
    sources+=("$ROOT/src/fcitx-utils/$f.cpp")
  done
  for f in "$ROOT"/src/libime/core/kenlm/lm/*.cc \
           "$ROOT"/src/libime/core/kenlm/util/*.cc \
           "$ROOT"/src/libime/core/kenlm/util/double-conversion/*.cc; do
    case "$f" in *test.cc|*main.cc) continue;; esac
    sources+=("$f")
  done
  for f in "$ROOT"/src/libime/core/*.cpp \
           "$ROOT"/src/libime/pinyin/*.cpp; do
    sources+=("$f")
  done
  sources+=("$ROOT/bridge/libime_bridge.cc")

  echo "== [$slice] compile ${#sources[@]} sources"
  # Parallel compile via xargs; object names carry
  # the full path flattened to avoid collisions.
  # Rebuild when the source or any vendored header is
  # newer than the object: existence-only caching
  # silently linked stale engine code locally (CI's
  # content-hash cache masked it there).
  local newest_hdr
  newest_hdr=$(find "$ROOT/src" "$ROOT/bridge" "$ROOT/zstd" \
    \( -name '*.h' -o -name '*.hh' -o -name '*.hpp' \) \
    -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null \
    | head -1 || true)
  printf '%s\n' "${sources[@]}" | \
  CXX_CMD="$cxx" CC_CMD="$cc" OBJDIR="$objdir" \
  NEWEST_HDR="$newest_hdr" \
  CXXFLAGS_STR="${cxxflags[*]} ${inc[*]}" \
  CFLAGS_STR="${cflags[*]} -I$ROOT/zstd" \
  xargs -P "$JOBS" -I{} sh -c '
    src="$1"
    obj="$OBJDIR/$(echo "$src" | tr / _).o"
    if [ -f "$obj" ] && [ "$obj" -nt "$src" ] && \
       { [ -z "$NEWEST_HDR" ] || [ "$obj" -nt "$NEWEST_HDR" ]; }; then
      exit 0
    fi
    case "$src" in
      *.c)   $CC_CMD $CFLAGS_STR -c "$src" -o "$obj" ;;
      *)     $CXX_CMD $CXXFLAGS_STR -c "$src" -o "$obj" ;;
    esac
  ' _ {}

  rm -f "$base/libime.a"
  "$ar" rcs "$base/libime.a" "$objdir"/*.o
  mkdir -p "$base/headers"
  cp "$ROOT/bridge/libime_bridge.h" "$base/headers/"
  ls -la "$base/libime.a"
}

fetch_boost
gen_headers

case "$MODE" in
  ios)
    build_slice iphoneos iphoneos arm64
    build_slice iphonesimulator-arm64 iphonesimulator arm64
    build_slice iphonesimulator-x86_64 iphonesimulator x86_64
    mkdir -p "$WORK/iphonesimulator/headers"
    cp "$ROOT/bridge/libime_bridge.h" \
      "$WORK/iphonesimulator/headers/"
    lipo -create \
      "$WORK/iphonesimulator-arm64/libime.a" \
      "$WORK/iphonesimulator-x86_64/libime.a" \
      -output "$WORK/iphonesimulator/libime.a"
    rm -rf "$BUILD/libime.xcframework"
    xcodebuild -create-xcframework \
      -library "$WORK/iphoneos/libime.a" \
        -headers "$WORK/iphoneos/headers" \
      -library "$WORK/iphonesimulator/libime.a" \
        -headers "$WORK/iphonesimulator/headers" \
      -output "$BUILD/libime.xcframework"
    echo "== xcframework slices:"
    find "$BUILD/libime.xcframework" -name '*.a' \
      -exec ls -la {} \;
    ;;
  desktop)
    build_slice desktop ""
    mkdir -p "$BUILD/desktop"
    cp "$WORK/desktop/libime.a" "$BUILD/desktop/libime.a"
    cp -R "$WORK/desktop/headers" "$BUILD/desktop/headers"
    echo "== desktop archive: $BUILD/desktop/libime.a"
    ;;
  *) echo "usage: $0 [ios|desktop]" >&2; exit 2 ;;
esac
