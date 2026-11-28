# SPDX-License-Identifier: Apache-2.0

CC ?= cc
BCC ?= bcc
AS86 ?= as86
LD86 ?= ld86
NASM ?= nasm
UEFI_CLANG ?= clang-21
UEFI_LINK ?= llvm-link-21
UEFI_OPT ?= opt-21
GDP_COMPILER ?= ../compiler/build/adapx-llc
GDP_HOST ?= ../host/target/debug/adapx-host
EDK2 ?=
UEFI_APP ?=
UEFI_OUTPUT ?= build/uefi-app.bin
PAYLOAD_START := 0x1d00
CHECK_C := -std=c89 -ffreestanding -Werror -Wall -Wextra -Wpedantic -Wundef \
	-Wconversion -Wsign-conversion -Wmissing-prototypes -Wstrict-prototypes

.PHONY: check update clean uefi-app check-uefi-app
check: build/boot.rom
	cmp boot.rom build/boot.rom

ifneq ($(strip $(EDK2)),)
check: check-uefi-app
endif

update: build/boot.rom
	cp build/boot.rom boot.rom

uefi-app:
	@test -n "$(EDK2)" && test -f "$(EDK2)/MdePkg/Include/Uefi.h" && \
		test -f "$(UEFI_APP)" || { \
		printf '%s\n' 'Set EDK2 to an EDK II tree and UEFI_APP to a UefiMain C source' >&2; \
		exit 2; }
	@set -eu; \
	if [ "$(UEFI_APP)" -ef "$(UEFI_OUTPUT)" ]; then \
		printf '%s\n' 'UEFI_OUTPUT would overwrite UEFI_APP' >&2; \
		exit 2; \
	fi; \
	work=$$(mktemp -d); \
	trap 'rm -rf "$$work"' EXIT HUP INT TERM; \
	compile() { \
		"$(UEFI_CLANG)" --target=i386-unknown-none-elf -malign-double \
			-fshort-wchar -ffreestanding -fno-builtin -fno-unroll-loops \
			-std=c11 -Os -Wall -Wextra -Wpedantic -Werror -Wformat=2 \
			-Wshadow -Wconversion -Wsign-conversion -Wundef \
			-isystem "$(EDK2)/MdePkg/Include" \
			-isystem "$(EDK2)/MdePkg/Include/Ia32" -emit-llvm -c "$$1" -o "$$2"; \
	}; \
	compile uefi/platform.c "$$work/platform.bc"; \
	compile uefi/protocols.c "$$work/protocols.bc"; \
	compile uefi/terminal.c "$$work/terminal.bc"; \
	compile uefi/events.c "$$work/events.bc"; \
	compile "$(UEFI_APP)" "$$work/app.bc"; \
	"$(UEFI_LINK)" "$$work/platform.bc" "$$work/protocols.bc" "$$work/events.bc" "$$work/terminal.bc" "$$work/app.bc" -o "$$work/linked.bc"; \
	"$(UEFI_OPT)" -passes='internalize,default<Os>,lower-switch' \
		-internalize-public-api-list=main "$$work/linked.bc" -o "$$work/app-gdp.bc"; \
	mkdir -p "$(dir $(UEFI_OUTPUT))"; \
	"$(GDP_COMPILER)" "$$work/app-gdp.bc" -o "$(UEFI_OUTPUT)"

check-uefi-app:
	$(MAKE) uefi-app UEFI_APP=uefi/console-test.c UEFI_OUTPUT=build/uefi-console-test.bin
	@set -eu; \
	work=$$(mktemp -d); \
	trap 'rm -rf "$$work"' EXIT HUP INT TERM; \
	printf '\033[B\377\000' > "$$work/key"; \
	printf '>?Events: HL\r\nDown selected\r\n\377\000Loader owns memory\r\n' > "$$work/expected"; \
	cd .. && sh guest/tests/boot.sh "$(abspath $(GDP_HOST))" \
		firmware/build/uefi-console-test.bin "$$work/key" "$$work/expected"

build/boot.rom: boot.c volume.c start.s reset.asm Makefile
	mkdir -p build
	$(CC) $(CHECK_C) -DPAYLOAD_START=$(PAYLOAD_START)U -fsyntax-only boot.c volume.c
	@set -eu; \
	diag=build/diagnostics; \
	run() { \
		if ! "$$@" > "$$diag" 2>&1 || test -s "$$diag"; then \
			cat "$$diag" >&2; \
			exit 1; \
		fi; \
	}; \
	run $(BCC) $(BCCFLAGS) -ansi -0 -I -W -A-O -DPAYLOAD_START=$(PAYLOAD_START)U -c -o build/boot.o boot.c; \
	run $(BCC) $(BCCFLAGS) -ansi -0 -I -W -A-O -c -o build/volume.o volume.c; \
	run $(AS86) -0 -u -o build/start.o start.s; \
	run $(LD86) -0 -d -T 0 -o build/boot.bin build/start.o build/boot.o build/volume.o; \
	run $(NASM) -w+error -f bin -DPAYLOAD_START=$(PAYLOAD_START) -o build/boot.rom reset.asm

clean:
	rm -rf build
