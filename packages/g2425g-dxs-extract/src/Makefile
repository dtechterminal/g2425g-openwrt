# SPDX-License-Identifier: GPL-2.0-only
# g2425g-dxs-extract; the OpenWrt package passes CC/CFLAGS/LDFLAGS.
# Host build: make -C src
CC ?= cc
CFLAGS ?= -Os
CFLAGS += -std=gnu11 -Wall -Wextra
OBJS = dxs-extract.o LzmaDec.o

g2425g-dxs-extract: $(OBJS)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $(OBJS)

dxs-extract.o: dxs-extract.c LzmaDec.h Types.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -c -o $@ $<

# public-domain LZMA SDK 4.65 decoder (LzmaDec.c, LzmaDec.h, Types.h), unmodified
LzmaDec.o: LzmaDec.c LzmaDec.h Types.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -Wno-unused-parameter -c -o $@ $<

clean:
	rm -f g2425g-dxs-extract *.o

.PHONY: clean
