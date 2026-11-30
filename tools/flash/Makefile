# Build slotwrite + bootflag.
#   make            -> static mipsel binaries in build/mipsel/ (for the stock firmware)
#   make host       -> native binaries in build/host/ (for test.sh)
#   make test       -> host build + ./test.sh
TOP      := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)
STAGING_DIR ?= $(TOP)/openwrt/staging_dir
TOOLCHAIN   := $(STAGING_DIR)/toolchain-mipsel_24kc_gcc-15.3.0_musl
CROSS_CC    := $(TOOLCHAIN)/bin/mipsel-openwrt-linux-gcc
export STAGING_DIR

CFLAGS_COMMON := -std=gnu11 -Wall -Wextra -Wno-sign-compare -D_FILE_OFFSET_BITS=64
SRCS_COMMON   := common.c
HDRS          := common.h
PROGS         := slotwrite bootflag

all: mipsel
mipsel: $(addprefix build/mipsel/,$(PROGS))
host:   $(addprefix build/host/,$(PROGS))

build/mipsel/%: %.c $(SRCS_COMMON) $(HDRS)
	@mkdir -p $(@D)
	$(CROSS_CC) $(CFLAGS_COMMON) -Os -static -s -o $@ $< $(SRCS_COMMON)

build/host/%: %.c $(SRCS_COMMON) $(HDRS)
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) -O2 -g -fsanitize=address,undefined -o $@ $< $(SRCS_COMMON)

test: host
	./test.sh

clean:
	rm -rf build

.PHONY: all mipsel host test clean
