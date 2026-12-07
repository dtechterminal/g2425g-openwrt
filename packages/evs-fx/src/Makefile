# libevs-fx: the 3GPP EVS fixed-point code (TS 26.452) as a shared library
# with the frame-at-a-time API of evs.h. Run in the unpacked c-code/ tree:
#   make -f <this> SHIM=<dir with evs_shim.c, evs.h, basop_mips.h>
# Only the evs_* functions are exported; the 3GPP code's many generic names
# (Syn_filt, Log2, ...) stay hidden.

SHIM     ?= .
SONAME    = libevs-fx.so.1
LIB       = libevs-fx.so.1.0
DIRS      = lib_com lib_enc lib_dec basic_op basic_math

# encoder.c and decoder.c are the reference command-line programs
SRCS      = $(filter-out lib_enc/encoder.c lib_dec/decoder.c,$(wildcard $(addsuffix /*.c,$(DIRS)))) \
            $(SHIM)/evs_shim.c
OBJS      = $(patsubst %.c,obj/%.o,$(notdir $(SRCS)))

CFLAGS   ?= -O2
CFLAGS   += -fPIC -fvisibility=hidden -DNDEBUG -w -MMD -MP $(addprefix -I,$(DIRS)) -I$(SHIM)
LDFLAGS  += -shared -Wl,-soname,$(SONAME) -Wl,--gc-sections -Wl,--no-undefined -Wl,-z,defs
LDLIBS   += -lm

vpath %.c $(DIRS) $(SHIM)

all: $(LIB)

obj:
	mkdir -p obj

obj/%.o: %.c | obj
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@

$(LIB): $(OBJS)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $(OBJS) $(LDLIBS)
	ln -sf $(LIB) $(SONAME)
	ln -sf $(SONAME) libevs-fx.so

-include $(OBJS:.o=.d)

clean:
	rm -rf obj $(LIB) $(SONAME) libevs-fx.so

.PHONY: all clean
