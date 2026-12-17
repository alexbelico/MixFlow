#!/bin/bash
# Build FFmpeg 8.1.1 for iOS arm64 (LGPL, audio only) into ios/ThirdParty/ffmpeg.
# This is the library build used by the manual "Build Unsigned IPA" workflow.
# Do not run it until that compile is approved.
set -euo pipefail

FFMPEG_VERSION=8.1.1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="${PREFIX:-$ROOT/ThirdParty/ffmpeg}"
STAMP="$PREFIX/.mixflow-ffmpeg-stamp"
URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"

# Exact configure flags. Keep this list in sync with the stamp so CI cache invalidates when it changes.
read -r -d '' CONFIGURE_FLAGS <<'EOF' || true
--enable-cross-compile
--target-os=darwin
--arch=arm64
--cpu=armv8
--disable-shared
--enable-static
--enable-pic
--disable-programs
--disable-doc
--disable-debug
--disable-gpl
--disable-version3
--disable-nonfree
--disable-autodetect
--disable-network
--disable-avdevice
--disable-swscale
--disable-audiotoolbox
--disable-videotoolbox
--disable-avfoundation
--disable-coreimage
--disable-appkit
--disable-securetransport
--disable-iconv
--disable-zlib
--disable-bzlib
--disable-lzma
--disable-xlib
--disable-sdl2
--disable-everything
--enable-avcodec
--enable-avformat
--enable-avfilter
--enable-swresample
--enable-protocol=file
--enable-demuxer=aac,aiff,flac,mov,mp3,ogg,wav
--enable-muxer=wav
--enable-decoder=aac,alac,flac,mp3float,opus,vorbis,pcm_f32be,pcm_f32le,pcm_f64le,pcm_s16be,pcm_s16le,pcm_s24be,pcm_s24le,pcm_s32be,pcm_s32le,pcm_s8,pcm_u8
--enable-encoder=pcm_s24le
--enable-parser=aac,flac,mpegaudio,opus,vorbis
--enable-filter=acompressor,adelay,afade,aformat,alimiter,amix,anull,aresample,asetpts,atrim,dcshift,deesser,equalizer,highpass,loudnorm,volume
EOF

HASH="$(printf '%s\n%s\n' "$FFMPEG_VERSION" "$CONFIGURE_FLAGS" | shasum -a 256 | awk '{print $1}')"
if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$HASH" && -f "$PREFIX/lib/libavfilter.a" ]]; then
  echo "FFmpeg ${FFMPEG_VERSION} already built at $PREFIX"
  exit 0
fi

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CC="$(xcrun --sdk iphoneos -f clang)"
AR="$(xcrun --sdk iphoneos -f ar)"
RANLIB="$(xcrun --sdk iphoneos -f ranlib)"
NM="$(xcrun --sdk iphoneos -f nm)"
MIN="16.0"
TARGET="arm64-apple-ios${MIN}"
CFLAGS="-target ${TARGET} -isysroot ${SDK} -fPIC -O3 -fvisibility=hidden"
LDFLAGS="-target ${TARGET} -isysroot ${SDK}"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
echo "Downloading FFmpeg ${FFMPEG_VERSION}"
curl -fsSL "$URL" -o "$WORKDIR/ffmpeg.tar.xz"
tar -xJf "$WORKDIR/ffmpeg.tar.xz" -C "$WORKDIR"
cd "$WORKDIR/ffmpeg-${FFMPEG_VERSION}"

# shellcheck disable=SC2086
./configure \
  --prefix="$PREFIX" \
  --cc="$CC" \
  --ar="$AR" \
  --ranlib="$RANLIB" \
  --nm="$NM" \
  --sysroot="$SDK" \
  --extra-cflags="$CFLAGS" \
  --extra-ldflags="$LDFLAGS" \
  $CONFIGURE_FLAGS

python3 - <<'PY'
from pathlib import Path
# FFmpeg 8 puts component switches in config_components.h, not config.h.
# abuffer/abuffersink are compiled unconditionally (buffersrc.o / buffersink.o).
text = "\n".join(Path(name).read_text(errors="replace") for name in ("config.h", "config_components.h"))
need = [
    "CONFIG_GPL 0",
    "CONFIG_NONFREE 0",
    "CONFIG_LOUDNORM_FILTER 1",
    "CONFIG_HIGHPASS_FILTER 1",
    "CONFIG_EQUALIZER_FILTER 1",
    "CONFIG_ACOMPRESSOR_FILTER 1",
    "CONFIG_ALIMITER_FILTER 1",
    "CONFIG_VOLUME_FILTER 1",
    "CONFIG_ARESAMPLE_FILTER 1",
    "CONFIG_AFADE_FILTER 1",
    "CONFIG_DCSHIFT_FILTER 1",
    "CONFIG_ANULL_FILTER 1",
    "CONFIG_AFORMAT_FILTER 1",
    "CONFIG_AMIX_FILTER 1",
    "CONFIG_ADELAY_FILTER 1",
    "CONFIG_ATRIM_FILTER 1",
    "CONFIG_ASETPTS_FILTER 1",
    "CONFIG_DEESSER_FILTER 1",
    "CONFIG_PCM_S24LE_ENCODER 1",
    "CONFIG_PCM_S24LE_DECODER 1",
    "CONFIG_MP3FLOAT_DECODER 1",
    "CONFIG_AAC_DECODER 1",
    "CONFIG_ALAC_DECODER 1",
    "CONFIG_FLAC_DECODER 1",
    "CONFIG_OPUS_DECODER 1",
    "CONFIG_VORBIS_DECODER 1",
    "CONFIG_WAV_DEMUXER 1",
    "CONFIG_WAV_MUXER 1",
    "CONFIG_MOV_DEMUXER 1",
    "CONFIG_FLAC_DEMUXER 1",
    "CONFIG_MP3_DEMUXER 1",
    "CONFIG_OGG_DEMUXER 1",
    "CONFIG_AIFF_DEMUXER 1",
    "CONFIG_AAC_DEMUXER 1",
    "CONFIG_AAC_PARSER 1",
    "CONFIG_FLAC_PARSER 1",
    "CONFIG_MPEGAUDIO_PARSER 1",
    "CONFIG_OPUS_PARSER 1",
    "CONFIG_VORBIS_PARSER 1",
    "CONFIG_FILE_PROTOCOL 1",
    "CONFIG_SWRESAMPLE 1",
]
missing = [n for n in need if f"#define {n}" not in text]
if missing:
    raise SystemExit("FFmpeg config missing: " + ", ".join(missing))
if "CONFIG_RUBBERBAND_FILTER 1" in text or "CONFIG_GPL 1" in text:
    raise SystemExit("Refusing a GPL or rubberband FFmpeg build")
print("FFmpeg config checks passed")
PY

make -j"$(sysctl -n hw.ncpu)"
make install
mkdir -p "$PREFIX"
printf '%s\n' "$HASH" > "$STAMP"
echo "Installed FFmpeg ${FFMPEG_VERSION} to $PREFIX"
echo "Configure flags:"
printf '%s\n' $CONFIGURE_FLAGS
