# SPDX-License-Identifier: GPL-2.0-only
# Host unit tests for the G-2425G GPON ONU engine, safety controller and
# identity parsers (the same C files that go into gpon-onu.ko).
#   make -C packages/g2425g-gpon-onu/test        build and run
#   make -C packages/g2425g-gpon-onu/test V=1    with the controller's event log
CC ?= cc
CFLAGS ?= -O2 -g
CFLAGS += -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter \
	  -fsanitize=address,undefined -fno-omit-frame-pointer \
	  -I../../g2425g-omci/src/include
SRC := ../src/onu-ploam.c ../src/onu-ctl.c ../src/onu-identity.c test_onu.c
OUT := $(or $(TMPDIR),/tmp)/g2425g-onu-test

all: run

$(OUT): $(SRC) ../src/onu-ploam.h ../src/onu-ctl.h ../src/onu-identity.h ../src/onu-compat.h ../src/onu-timing.h \
	../src/onu-vlan.h ../../g2425g-omci/src/include/g2425g_omci_uapi.h
	$(CC) $(CFLAGS) -o $@ $(SRC)

run: $(OUT)
	$(OUT) $(if $(V),-v)

.PHONY: all run
