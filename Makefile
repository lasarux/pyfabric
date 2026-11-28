# PyFabric — Pure ARM64 Assembly FPGA-Inspired Python Compiler
# Supports: macOS Apple Silicon (arm64-apple-darwin) & Linux AArch64 (aarch64-linux-gnu)

UNAME_S := $(shell uname -s)

SRCS := src/main.s \
        src/runtime.s \
        src/bm_stub.s \
        src/lexer.s \
        src/synth.s \
        src/opt.s \
        src/pnr.s \
        src/bitstream.s

OBJS := $(patsubst src/%.s,build/%.o,$(SRCS))
TARGET := pyfabric

ifeq ($(UNAME_S),Darwin)
    AS      := /usr/bin/as
    LD      := /usr/bin/ld
    SDK     := $(shell xcrun --show-sdk-path 2>/dev/null || echo /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk)
    ASFLAGS := -arch arm64 -Isrc
    LDFLAGS := -arch arm64 -syslibroot $(SDK) -lSystem -e _main
    LINK_CMD = $(LD) $(LDFLAGS) -o $@ $(OBJS)
else
    AS      := as
    CC      := cc
    ASFLAGS := --defsym __LINUX__=1 -Isrc
    LINK_CMD = $(CC) -no-pie -o $@ $(OBJS)
endif

.PHONY: all clean test bench

all: $(TARGET)

build:
	mkdir -p build

build/%.o: src/%.s src/defs.inc | build
	$(AS) $(ASFLAGS) -o $@ $<

$(TARGET): $(OBJS)
	$(LINK_CMD)

test: $(TARGET)
	python3 tests/run_tests.py

bench: $(TARGET)
	python3 bench/benchmark.py

clean:
	rm -rf build $(TARGET)
