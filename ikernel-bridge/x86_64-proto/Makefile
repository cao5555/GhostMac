CC ?= clang
CFLAGS ?= -O2 -Wall -Wextra

all: x86_64_macho_probe

x86_64_macho_probe: x86_64_macho_probe.c x86_64_abi.h
	$(CC) $(CFLAGS) -o $@ x86_64_macho_probe.c

test: x86_64_macho_probe
	./x86_64_macho_probe /bin/echo

clean:
	rm -f x86_64_macho_probe
