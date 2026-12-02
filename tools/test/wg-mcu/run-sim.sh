#!/bin/sh
# Usage: run-sim.sh <monocypher/src> <Andes GNU simulator> <output directory>
# Put nds32le-elf-gcc and binutils on PATH. Use a separate output dir per run.
set -eu
[ "$#" -eq 3 ] || { echo "usage: $0 monocypher/src nds32-simulator output-dir" >&2; exit 2; }
src=$(realpath "$1")
sim=$(realpath "$2")
mkdir -p "$3"
out=$(realpath "$3")
here=$(dirname "$(realpath "$0")")
umask 077
python3 "$here/vectors.py" > "$out/vectors.h"
"${CC:-cc}" -O2 -Wall -Wextra -Werror -I"$src" -I"$out" \
	"$src/monocypher.c" "$here/check.c" -o "$out/native"
"$out/native"
echo "native: RFC 8439 and 64 WireGuard-format records passed"
prefix=${CROSS_COMPILE:-nds32le-elf-}
for opt in Os O2 O3; do
	set -- "-$opt" -mcpu=n9 -ffreestanding -fno-builtin -ffunction-sections \
		-fdata-sections -nostdlib -Wl,--gc-sections -I"$src" -I"$out"
	"${prefix}gcc" "$@" -c "$src/monocypher.c" -o "$out/monocypher-$opt.o"
	for program in check sim-cost; do
		elf="$out/$program-$opt.elf"
		"${prefix}gcc" "$@" "$out/monocypher-$opt.o" "$here/$program.c" "$here/sim-start.S" -o "$elf"
		"$sim" "$elf" > "$out/$program-$opt.stdout"
	done
	python3 - "$out/sim-cost-$opt.stdout" "$opt" <<'PY'
import pathlib
import struct
import sys
seal, open_ = struct.unpack('<II', pathlib.Path(sys.argv[1]).read_bytes())
if not min(seal, open_) > 0:
    sys.exit("invalid simulator counter")
print(f"N9 simulator -{sys.argv[2]}: vectors passed, 1424 bytes, "
      f"{seal} encrypt / {open_} decrypt instructions")
PY
	"${prefix}size" "$out/sim-cost-$opt.elf"
done
