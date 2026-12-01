# Flow-offload hairpin tools (notes/research/hw-accel.md §8.3 and §14).
#   make          udpblast for the PC, soak for the box (static, MIPS32)
# The box binary uses the OpenWrt toolchain from ../../../openwrt.
TOP     := $(abspath ../../../openwrt)
TC      := $(firstword $(wildcard $(TOP)/staging_dir/toolchain-mipsel_24kc_gcc-*_musl))
CROSS   ?= $(TC)/bin/mipsel-openwrt-linux-musl-

all: udpblast soak

udpblast: udpblast.c
	$(CC) -O2 -Wall -o $@ $<

soak: soak.c
	STAGING_DIR=$(TOP)/staging_dir $(CROSS)gcc -O2 -Wall -static -mno-mips16 -o $@ $<

clean:
	rm -f udpblast soak

.PHONY: all clean
