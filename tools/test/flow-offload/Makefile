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

# A host uci for ppe-default-test.sh, built from the uci source in OpenWrt's
# dl/ (fetched by any OpenWrt build). Only the CLI, so no libubox is needed.
#   make host-uci && tools/test/flow-offload/ppe-default-test.sh
UCI_SRC := $(lastword $(sort $(wildcard $(TOP)/dl/uci-*.tar.*)))

host-uci: build/uci

build/uci:
	@test -n "$(UCI_SRC)" || { echo "no uci source in $(TOP)/dl"; exit 1; }
	rm -rf build/uci-src && mkdir -p build/uci-src
	tar -xf $(UCI_SRC) -C build/uci-src --strip-components=1
	: > build/uci-src/uci_config.h
	$(CC) -O1 -o $@ $(addprefix build/uci-src/,cli.c libuci.c file.c util.c delta.c parse.c) -ldl

clean:
	rm -rf udpblast soak build

.PHONY: all clean host-uci
