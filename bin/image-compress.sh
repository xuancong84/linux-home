#!/usr/bin/env bash
# image-compress.sh - shrink an image to approx. a given fraction of its original file size,
#                     optionally converting between formats (by output file extension).
#
# Usage: image-compress.sh [-n] input.img output.img [ratio]
#   ratio  target output size / input size (default 0.5)
#   -n     PNG/lossless outputs: never reduce the colour palette, only downscale
#
# Strategy:
#   lossy output (jpg/jpeg/webp/avif/heic/jxl):
#       binary-search the quality setting at full resolution; if even the lowest
#       acceptable quality is too big, binary-search the width at that quality.
#   lossless output (png/gif/bmp/tif/...):
#       1) strip + max compression; 2) quantize to 256 colours (unless -n);
#       3) binary-search the width.
# Requires ImageMagick (magick or convert). Uses pngquant for PNG quantization if installed.

set -euo pipefail

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-1}"; }

NO_QUANT=0
while getopts "nh" opt; do
	case $opt in
		n) NO_QUANT=1 ;;
		h) usage 0 ;;
		*) usage ;;
	esac
done
shift $((OPTIND - 1))

[ $# -lt 2 ] || [ $# -gt 3 ] && usage
IN=$1
OUT=$2
RATIO=${3:-0.5}

[ -f "$IN" ] || { echo "Error: input file '$IN' not found" >&2; exit 1; }
awk -v r="$RATIO" 'BEGIN{exit !(r+0 > 0)}' || { echo "Error: ratio must be a positive number" >&2; exit 1; }

if command -v magick >/dev/null; then IM=(magick); ID=(magick identify)
elif command -v convert >/dev/null; then IM=(convert); ID=(identify)
else echo "Error: ImageMagick is required (apt install imagemagick)" >&2; exit 1; fi

ext=${OUT##*.}; ext=${ext,,}
[ "$ext" = "$OUT" ] && { echo "Error: output file needs an extension (e.g. .jpg, .png)" >&2; exit 1; }

IN_SIZE=$(stat -c %s "$IN")
TARGET=$(awk -v s="$IN_SIZE" -v r="$RATIO" 'BEGIN{printf "%d", s*r}')
ORIG_W=$("${ID[@]}" -format '%w' "$IN[0]")

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
CAND="$TMP/cand.$ext"
BEST="$TMP/best.$ext"

# Common pre-processing; formats without alpha get a white background.
PRE=("$IN[0]" -auto-orient -strip)
case $ext in
	jpg|jpeg|bmp) PRE+=(-background white -alpha remove -alpha off) ;;
esac

fsize() { stat -c %s "$1"; }

# render <width> <extra args...>  -> writes $CAND, prints its size
render() {
	local w=$1; shift
	local rs=()
	[ "$w" -lt "$ORIG_W" ] && rs=(-resize "${w}x")
	"${IM[@]}" "${PRE[@]}" "${rs[@]}" "$@" "$CAND"
	fsize "$CAND"
}

# keep the candidate as best
keep() { cp -f "$CAND" "$BEST"; }

# binary-search the largest width (16..ORIG_W) whose output fits; extra args passed to render
search_width() {
	local lo=16 hi=$ORIG_W mid sz found=0
	while [ "$lo" -le "$hi" ]; do
		mid=$(( (lo + hi) / 2 ))
		sz=$(render "$mid" "$@")
		if [ "$sz" -le "$TARGET" ]; then keep; found=1; lo=$((mid + 1)); else hi=$((mid - 1)); fi
	done
	[ $found -eq 1 ] || { render 16 "$@" >/dev/null; keep; }   # can't reach target; smallest possible
}

case $ext in
	jpg|jpeg|webp|avif|heic|jxl)
		QMIN=${QMIN:-30}   # below this quality we prefer downscaling instead
		lo=$QMIN hi=100 found=0
		while [ "$lo" -le "$hi" ]; do
			q=$(( (lo + hi) / 2 ))
			sz=$(render "$ORIG_W" -quality "$q")
			if [ "$sz" -le "$TARGET" ]; then keep; found=1; bq=$q; lo=$((q + 1)); else hi=$((q - 1)); fi
		done
		if [ $found -eq 1 ]; then
			info="quality=$bq"
		else
			search_width -quality "$QMIN"
			info="quality=$QMIN, downscaled"
		fi
		;;
	*)
		PNGOPT=()
		[ "$ext" = png ] && PNGOPT=(-define png:compression-level=9 -define png:compression-strategy=1)
		sz=$(render "$ORIG_W" "${PNGOPT[@]}")
		if [ "$sz" -le "$TARGET" ]; then
			keep; info="lossless"
		else
			QARGS=("${PNGOPT[@]}"); qlabel=""
			if [ $NO_QUANT -eq 0 ] && [ "$ext" != gif ]; then   # gif is already paletted
				if [ "$ext" = png ] && command -v pngquant >/dev/null; then
					render "$ORIG_W" "${PNGOPT[@]}" >/dev/null
					pngquant --force --strip --speed 1 --output "$TMP/q.png" 256 -- "$CAND" && mv -f "$TMP/q.png" "$CAND"
					sz=$(fsize "$CAND")
				else
					sz=$(render "$ORIG_W" -dither FloydSteinberg -colors 256 "${PNGOPT[@]}")
				fi
				QARGS=(-dither FloydSteinberg -colors 256 "${PNGOPT[@]}"); qlabel="256 colours, "
			fi
			if [ "$sz" -le "$TARGET" ]; then
				keep; info="256 colours"
			else
				search_width "${QARGS[@]}"
				info="${qlabel}downscaled"
			fi
		fi
		;;
esac

mv -f "$BEST" "$OUT"
OUT_SIZE=$(fsize "$OUT")
read -r W H < <("${ID[@]}" -format '%w %h\n' "$OUT[0]")
awk -v i="$IN_SIZE" -v o="$OUT_SIZE" -v t="$TARGET" -v w="$W" -v h="$H" -v info="$info" -v f="$OUT" 'BEGIN{
	printf "%s: %d -> %d bytes (ratio %.3f, target %d), %dx%d, %s\n", f, i, o, o/i, t, w, h, info }'
[ "$OUT_SIZE" -le "$TARGET" ] || echo "Warning: could not reach target size" >&2
