# PyFabric — Pure ARM64 Assembly FPGA-Inspired Python Compiler
# Supports: macOS Apple Silicon (arm64-apple-darwin) & Linux AArch64 (aarch64-linux-gnu)

UNAME_S := $(shell uname -s)

CORE_SRCS := src/runtime.s \
             src/bm_stub.s \
             src/lexer.s \
             src/synth.s \
             src/opt.s \
             src/pnr.s \
             src/bitstream.s \
             src/verilog.s

SRCS     := src/main.s $(CORE_SRCS)
LIB_SRCS := $(CORE_SRCS) src/api.s

OBJS     := $(patsubst src/%.s,build/%.o,$(SRCS))
LIB_OBJS := $(patsubst src/%.s,build/%.o,$(LIB_SRCS))
TARGET   := pyfabric

ifeq ($(UNAME_S),Darwin)
    AS       := /usr/bin/as
    LD       := /usr/bin/ld
    SDK      := $(shell xcrun --show-sdk-path 2>/dev/null || echo /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk)
    ASFLAGS  := -arch arm64 -Isrc
    LDFLAGS  := -arch arm64 -syslibroot $(SDK) -lSystem -e _main
    LINK_CMD  = $(LD) $(LDFLAGS) -o $@ $(OBJS)
    LIB_TARGET := libpyfabric.dylib
    LIB_CMD   = $(LD) -dylib -arch arm64 -syslibroot $(SDK) -lSystem -install_name @rpath/libpyfabric.dylib -o $@ $(LIB_OBJS)
else
    AS       := as
    CC       := cc
    ASFLAGS  := --defsym __LINUX__=1 -Isrc
    LINK_CMD  = $(CC) -no-pie -o $@ $(OBJS)
    LIB_TARGET := libpyfabric.so
    LIB_CMD   = $(CC) -shared -Wl,-Bsymbolic -o $@ $(LIB_OBJS)
endif

.PHONY: all lib clean test bench

all: $(TARGET) $(LIB_TARGET)

lib: $(LIB_TARGET)

build:
	mkdir -p build

build/%.o: src/%.s src/defs.inc | build
	$(AS) $(ASFLAGS) -o $@ $<

$(TARGET): $(OBJS)
	$(LINK_CMD)

$(LIB_TARGET): $(LIB_OBJS)
	$(LIB_CMD)

test: $(TARGET) $(LIB_TARGET)
	python3 tests/run_tests.py
	python3 tests/test_libpyfabric.py
	python3 tests/test_verilog_and_safety.py

bench: $(TARGET)
	python3 bench/benchmark.py

clean:
	rm -rf build $(TARGET) libpyfabric.dylib libpyfabric.so
