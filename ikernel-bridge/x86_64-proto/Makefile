CC ?= clang
X86_CC ?= x86_64-linux-gnu-gcc
CFLAGS ?= -O2 -Wall -Wextra

all: x86_64_macho_probe

x86_64_macho_probe: x86_64_macho_probe.c x86_64_abi.h
	$(CC) $(CFLAGS) -o $@ x86_64_macho_probe.c

# Build real x86_64 macOS Mach-O test guest on macOS host
hello_darwin_x86_64: hello_darwin_x86_64.S
	clang -arch x86_64 -nostdlib -static -e _main -o $@ hello_darwin_x86_64.S

# Build Linux x86_64 ELF runner (run on ARM64 Linux via Rosetta 2 / FEX / qemu-x86_64)
ikernel_x86_64_runner: ikernel_x86_64_runner.c entry_x86_64.S x86_64_abi.h
	$(X86_CC) $(CFLAGS) -static -o $@ ikernel_x86_64_runner.c entry_x86_64.S

test: x86_64_macho_probe
	./x86_64_macho_probe /bin/echo

clean:
	rm -f x86_64_macho_probe hello_darwin_x86_64 ikernel_x86_64_runner
