#!/usr/bin/env bash
# Generates sample photos and videos for the tests. Usage: make_samples.sh <empty folder>
set -e
root="$1"
[ -n "$root" ] && [ ! -e "$root" ] || { echo "Give a folder that does not exist yet"; exit 1; }
src="$root/source"
mkdir -p "$src/phone/sub" "$src/copies" "$root/photos/Album 2026/01 Jan" "$root/videos"

exif() { # file, date: insert a minimal EXIF block holding DateTimeOriginal (and orientation $3)
	python - "$1" "$2" "${3:-1}" <<'PY'
import struct, sys
path, date, orient = sys.argv[1], sys.argv[2].encode() + b"\0", int(sys.argv[3])
ifd0 = struct.pack(">HHHIHHHHIII", 2, 0x0112, 3, 1, orient, 0, 0x8769, 4, 1, 38, 0)
sub = struct.pack(">HHHIII", 1, 0x9003, 2, 20, 56, 0)
body = b"Exif\0\0MM\0*" + struct.pack(">I", 8) + ifd0 + sub + date
data = open(path, "rb").read()
open(path, "wb").write(data[:2] + b"\xff\xe1" + struct.pack(">H", len(body) + 2) + body + data[2:])
PY
}

scene() { # seed, file, size
	magick -size 1600x1200 -seed "$1" plasma:fractal -blur 0x6 -resize "$3" -strip -quality 92 "$2"
}

n=1
for date in "2025:01:05 10:00:00" "2025:01:20 11:00:00" "2026:01:03 09:00:00" "2026:06:11 12:00:00" "2026:06:12 12:00:00" "2026:08:30 18:30:00"; do
	scene $n "$src/phone/IMG_00$n.jpg" 1600x1200
	exif "$src/phone/IMG_00$n.jpg" "$date"
	n=$((n + 1))
done
head -c 300000 /dev/urandom >> "$src/phone/IMG_002.jpg"                                       # too big for the quick check to read whole
cp "$src/phone/IMG_001.jpg" "$src/copies/IMG_001 - Copy.jpg"                                  # identical
magick "$src/phone/IMG_004.jpg" -resize 50% -quality 60 "$src/copies/IMG_004 small.jpg"        # similar, lower quality
scene 20 "$src/phone/sub/sideways.jpg" 1200x900
exif "$src/phone/sub/sideways.jpg" "2005:03:09 08:00:00" 6                                     # rotated
scene 21 "$src/phone/sub/Zoë & Łukasz 100%.png" 800x600                                        # awkward name, no date taken
magick -size 800x600 xc:skyblue "$src/phone/sub/plain blue.jpg"
magick -size 800x600 xc:darkred "$src/phone/sub/plain red.jpg"                                 # plain pictures must not match
echo "not a picture" > "$src/phone/sub/broken.jpg"
echo "ignore me" > "$src/phone/notes.txt"

ffmpeg -v error -f lavfi -i testsrc2=size=640x360:rate=25:duration=6 -metadata creation_time="2026-06-15T10:00:00Z" -pix_fmt yuv420p "$src/phone/clip.mp4"
ffmpeg -v error -i "$src/phone/clip.mp4" -vf scale=320:180 -crf 32 -map_metadata 0 "$src/copies/clip small.mp4"
ffmpeg -v error -f lavfi -i mandelbrot=size=640x360:rate=25 -t 6 -metadata creation_time="2026-06-16T10:00:00Z" -pix_fmt yuv420p "$src/phone/other.mp4"

scene 50 "$root/photos/Album 2026/01 Jan/IMG_003.jpg" 400x300                                  # same name, different picture
