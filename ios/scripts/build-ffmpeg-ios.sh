#!/bin/bash
# Build FFmpeg 8.1.1 as static iOS arm64 libraries for MixFlow.
# LGPL only (no --enable-gpl, no --enable-nonfree, no --enable-version3).
# Audio-only. No rubberband. Installed into ios/ThirdParty/ffmpeg.
#
# This is the configure line the IPA workflow runs. Do not add GPL components.
set -euo pipefail

FFMPEG_VERSION=8.1.1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="${1:-$ROOT/ThirdParty/ffmpeg}"
MIN_IOS=16.0
STAMP="$PREFIX/mixflow-ffmpeg-stamp.txt"

if [[ -f "$STAMP" && -f "$PREFIX/lib/libavfilter.a" && -f "$PREFIX/lib/libavcodec.a" && -f "$PREFIX/include/libavfilter/avfilter.h" ]]; then
  if grep -q "ffmpeg-${FFMPEG_VERSION}-ios-arm64-lgpl-audio-v1" "$STAMP"; then
    echo "FFmpeg ${FFMPEG_VERSION} already built at $PREFIX"
    exit 0
  fi
fi

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CC="$(xcrun --sdk iphoneos -f clang)"
AR="$(xcrun --sdk iphoneos -f ar)"
RANLIB="$(xcrun --sdk iphoneos -f ranlib)"
NM="$(xcrun --sdk iphoneos -f nm)"
CFLAGS="-arch arm64 -target arm64-apple-ios${MIN_IOS} -isysroot ${SDK} -miphoneos-version-min=${MIN_IOS} -fembed-bitcode-marker -O3"
LDFLAGS="-arch arm64 -target arm64-apple-ios${MIN_IOS} -isysroot ${SDK} -miphoneos-version-min=${MIN_IOS}"

# Exact flags. Repeated --enable-* because a comma is not a list.
CONFIGURE_FLAGS=(
  --prefix="$PREFIX"
  --enable-cross-compile
  --arch=arm64
  --target-os=darwin
  --cc="$CC"
  --ar="$AR"
  --ranlib="$RANLIB"
  --nm="$NM"
  --sysroot="$SDK"
  --extra-cflags="$CFLAGS"
  --extra-ldflags="$LDFLAGS"
  --enable-pic
  --disable-shared
  --enable-static
  --disable-programs
  --disable-doc
  --disable-htmlpages
  --disable-manpages
  --disable-podpages
  --disable-txtpages
  --disable-debug
  --disable-x86asm
  --disable-avdevice
  --disable-swscale
  --disable-network
  --disable-autodetect
  --disable-everything
  --disable-gpl
  --disable-nonfree
  --disable-version3
  --disable-iconv
  --disable-zlib
  --disable-bzlib
  --disable-lzma
  --disable-audiotoolbox
  --disable-videotoolbox
  --disable-avfoundation
  --disable-coreimage
  --disable-securetransport
  --disable-appkit
  --disable-metal
  --enable-avcodec
  --enable-avformat
  --enable-avfilter
  --enable-swresample
  --enable-avutil
  --enable-pthreads
  --enable-protocol=file
  --enable-demuxer=wav
  --enable-demuxer=flac
  --enable-demuxer=mp3
  --enable-demuxer=mov
  --enable-demuxer=aac
  --enable-demuxer=ogg
  --enable-demuxer=aiff
  --enable-muxer=wav
  --enable-muxer=null
  --enable-decoder=pcm_s16le
  --enable-decoder=pcm_s16be
  --enable-decoder=pcm_s24le
  --enable-decoder=pcm_s24be
  --enable-decoder=pcm_s32le
  --enable-decoder=pcm_s32be
  --enable-decoder=pcm_f32le
  --enable-decoder=pcm_f32be
  --enable-decoder=pcm_f64le
  --enable-decoder=pcm_f64be
  --enable-decoder=pcm_u8
  --enable-decoder=pcm_s8
  --enable-decoder=pcm_alaw
  --enable-decoder=pcm_mulaw
  --enable-decoder=flac
  --enable-decoder=mp3
  --enable-decoder=mp3float
  --enable-decoder=aac
  --enable-decoder=aac_latm
  --enable-decoder=vorbis
  --enable-decoder=opus
  --enable-decoder=alac
  --enable-encoder=pcm_s24le
  --enable-parser=mpegaudio
  --enable-parser=aac
  --enable-parser=aac_latm
  --enable-parser=flac
  --enable-parser=vorbis
  --enable-parser=opus
  --enable-bsf=aac_adtstoasc
  --enable-bsf=null
  --enable-filter=loudnorm
  --enable-filter=highpass
  --enable-filter=equalizer
  --enable-filter=acompressor
  --enable-filter=alimiter
  --enable-filter=volume
  --enable-filter=aresample
  --enable-filter=afade
  --enable-filter=dcshift
  --enable-filter=anull
  --enable-filter=aformat
)

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mixflow-ffmpeg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
echo "Downloading FFmpeg ${FFMPEG_VERSION}"
curl -fL --retry 3 -o "$WORK/ffmpeg.tar.xz" "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"
tar -xJf "$WORK/ffmpeg.tar.xz" -C "$WORK"
cd "$WORK/ffmpeg-${FFMPEG_VERSION}"

echo "Configuring FFmpeg ${FFMPEG_VERSION} for iOS arm64 (LGPL, audio only)"
./configure "${CONFIGURE_FLAGS[@]}"

if grep -q '^#define CONFIG_GPL 1' config.h; then
  echo "error: CONFIG_GPL was enabled" >&2
  exit 1
fi
if grep -q '^#define CONFIG_NONFREE 1' config.h; then
  echo "error: CONFIG_NONFREE was enabled" >&2
  exit 1
fi
if grep -q 'RUBBERBAND 1' config.h config_components.h; then
  echo "error: rubberband was enabled" >&2
  exit 1
fi
for name in LOUDNORM HIGHPASS EQUALIZER ACOMPRESSOR ALIMITER VOLUME ARESAMPLE AFADE DCSHIFT ANULL AFORMAT; do
  if ! grep -q "^#define CONFIG_${name}_FILTER 1" config_components.h; then
    echo "error: filter ${name} was not enabled" >&2
    exit 1
  fi
done
for name in PCM_S24LE_ENCODER FLAC_DECODER MP3FLOAT_DECODER AAC_DECODER VORBIS_DECODER OPUS_DECODER ALAC_DECODER PCM_S24LE_DECODER; do
  if ! grep -q "^#define CONFIG_${name} 1" config_components.h; then
    echo "error: codec ${name} was not enabled" >&2
    exit 1
  fi
done

JOBS="$(sysctl -n hw.ncpu)"
make -j"$JOBS"
rm -rf "$PREFIX"
make install

mkdir -p "$PREFIX"
{
  echo "ffmpeg-${FFMPEG_VERSION}-ios-arm64-lgpl-audio-v1"
  printf '%s\n' "${CONFIGURE_FLAGS[@]}"
} > "$STAMP"
echo "Installed FFmpeg ${FFMPEG_VERSION} to $PREFIX"
