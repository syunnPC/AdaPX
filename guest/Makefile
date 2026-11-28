# SPDX-License-Identifier: Apache-2.0

GNAT_LLVM ?= llvm-gcc
GNAT_RTS ?=
GNAT_TARGET ?= i386-unknown-none-elf
LLVM_LINK ?= llvm-link-21
OPT ?= opt-21
GDP_COMPILER ?= ../compiler/build/adapx-llc
GDP_HOST ?= ../host/target/debug/adapx-host
GNATPROVE ?= gnatprove
GNATMAKE ?= gnatmake
GNAT_BINDER ?= llvm-gnatbind
APP_CLANG ?= clang-21
PYTHON ?= python3
APP_RTS ?= adapx-eh
APP_TASKS ?= 4
MODULE_RTS ?= zfp
APP_DIR ?=
APP_MAIN ?=

BUILD := build
UNITS := adapx_rt adapx_rt-serial_scheduling adapx_rt-serial adapx_rt-console \
	adapx_rt-shared adapx_rt-launch native_ipc \
	adapx_rt-storage storage_app sample_app adapx_rt-module_control module_loader boot
IR := $(UNITS:%=$(BUILD)/%.ll) $(BUILD)/exception_runtime.bc
DIAGNOSTIC_IR := $(addprefix $(BUILD)/,adapx_rt.ll adapx_rt-serial_scheduling.ll \
	adapx_rt-serial.ll adapx_rt-console.ll diagnose.ll)
ADA_FLAGS := --target=$(GNAT_TARGET) -gnat2022 -gnatwa -gnatwe -gnatyg -gnato \
	-gnatN -O1 -fno-unroll-loops -S -emit-llvm
ifneq ($(strip $(GNAT_RTS)),)
ADA_FLAGS += "--RTS=$(abspath $(GNAT_RTS))"
endif

.PHONY: all run application run-application module check check-runtime check-application-exceptions check-tasking check-c-format check-modules prove update clean
all: $(BUILD)/adapx-rt.bin $(BUILD)/diagnose.bin

run: adapx-rt.bin
	cd .. && "$(abspath $(GDP_HOST))" --serial-boot guest/adapx-rt.bin

application:
	mkdir -p "$(BUILD)/apps"
	APP_TASKS="$(APP_TASKS)" MODULE_ENTRY="$(MODULE_ENTRY)" \
		sh build_application.sh "$(APP_DIR)" "$(APP_MAIN)" \
		"$(abspath $(BUILD)/apps)/$(APP_MAIN).bin" "$(GNAT_TARGET)" "$(APP_RTS)" \
		"$(GNAT_LLVM)" "$(GNAT_BINDER)" "$(LLVM_LINK)" "$(OPT)" \
		"$(abspath $(GDP_COMPILER))" "$(APP_CLANG)"

module: APP_RTS = $(MODULE_RTS)
module: MODULE_ENTRY = 1
module: application
	"$(PYTHON)" module_frame.py "$(BUILD)/apps/$(APP_MAIN).bin" \
		"$(BUILD)/apps/$(APP_MAIN).serial"

run-application: application
	cd .. && "$(abspath $(GDP_HOST))" --serial-boot \
		guest/$(BUILD)/apps/$(APP_MAIN).bin

check: all check-runtime check-application-exceptions check-tasking check-c-format
	cmp adapx-rt.bin "$(BUILD)/adapx-rt.bin"
	cmp diagnose.bin "$(BUILD)/diagnose.bin"
	cd .. && sh guest/tests/boot.sh "$(abspath $(GDP_HOST))" \
		guest/adapx-rt.bin guest/tests/boot.in guest/tests/boot.txt --clocks
	$(MAKE) application APP_DIR=tests/application APP_MAIN=application_main
	cd .. && printf '%s' '' | sh guest/tests/boot.sh "$(abspath $(GDP_HOST))" \
		guest/$(BUILD)/apps/application_main.bin - guest/tests/application.txt
	$(MAKE) check-modules

check-modules: $(BUILD)/adapx-rt.bin
	$(MAKE) module APP_DIR=tests/segmented_module APP_MAIN=inventory_main
	$(MAKE) module APP_RTS=adapx-eh APP_DIR=tests/module APP_MAIN=module_main
	$(MAKE) module APP_DIR=tests/fault_module APP_MAIN=module_fault
	cd .. && { printf 'l00000000f5\nl00\n'; \
		cat guest/$(BUILD)/apps/inventory_main.serial \
		    guest/$(BUILD)/apps/module_fault.serial \
		    guest/$(BUILD)/apps/module_main.serial; \
		printf 'q\n'; } | GDP_TEST_STEPS=48000000 sh guest/tests/boot.sh \
		"$(abspath $(GDP_HOST))" guest/$(BUILD)/adapx-rt.bin - guest/tests/module.txt

update: all
	cp "$(BUILD)/adapx-rt.bin" adapx-rt.bin
	cp "$(BUILD)/diagnose.bin" diagnose.bin

check-runtime:
	mkdir -p "$(BUILD)/runtime-checks"
	cd "$(BUILD)/runtime-checks" && "$(GNATMAKE)" -q -I../../src \
		-gnat2022 -gnatwa -gnatwe -gnatyg -gnata ../../tests/runtime_checks.adb
	"$(BUILD)/runtime-checks/runtime_checks"

check-application-exceptions:
	$(MAKE) application APP_RTS=adapx-eh APP_DIR=tests/exception APP_MAIN=exception_main
	cd .. && printf '%s' '' | sh guest/tests/boot.sh "$(abspath $(GDP_HOST))" \
		guest/$(BUILD)/apps/exception_main.bin - guest/tests/exception.txt

check-tasking:
	$(MAKE) application APP_RTS=adapx-tasking APP_TASKS=3 APP_DIR=tests/tasking \
		APP_MAIN=tasking_main
	cd .. && printf '%s' xy | GDP_TEST_STORAGE_ARRAYS=2 sh guest/tests/boot.sh \
		"$(abspath $(GDP_HOST))" guest/$(BUILD)/apps/tasking_main.bin - guest/tests/tasking.txt
	$(MAKE) application APP_RTS=adapx-tasking APP_TASKS=2 \
		APP_DIR=tests/task_exceptions APP_MAIN=exception_task
	cd .. && printf '%s' '' | sh guest/tests/boot.sh "$(abspath $(GDP_HOST))" \
		guest/$(BUILD)/apps/exception_task.bin - guest/tests/task_exceptions.txt

check-c-format:
	mkdir -p "$(BUILD)/apps"
	"$(APP_CLANG)" --target="$(GNAT_TARGET)" -std=c11 -ffreestanding \
		-fno-builtin -Wall -Wextra -Werror -O1 -emit-llvm -c \
		../compiler/tests/format.c -o "$(BUILD)/apps/c-format.bc"
	"$(GDP_COMPILER)" "$(BUILD)/apps/c-format.bc" -o "$(BUILD)/apps/c-format.bin"
	cd .. && printf '%s' '' | sh guest/tests/boot.sh "$(abspath $(GDP_HOST))" \
		guest/$(BUILD)/apps/c-format.bin - guest/tests/c_format.txt

prove:
	"$(GNATPROVE)" -P adapx_rt.gpr -U --mode=all --level=2 --warnings=error \
		--checks-as-errors=on

$(BUILD)/adapx-rt.bin: $(BUILD)/adapx-rt.ll $(GDP_COMPILER)
$(BUILD)/diagnose.bin: $(BUILD)/diagnostic.ll $(GDP_COMPILER)
$(BUILD)/adapx-rt.bin $(BUILD)/diagnose.bin:
	"$(GDP_COMPILER)" --compact-data "$<" -o "$@"

$(BUILD)/adapx-rt.ll: $(BUILD)/linked.bc Makefile
$(BUILD)/diagnostic.ll: $(BUILD)/diagnostic.bc Makefile
$(BUILD)/adapx-rt.ll $(BUILD)/diagnostic.ll:
	"$(OPT)" -passes='internalize,default<Oz>,iroutliner,globaldce,lower-switch' \
		-internalize-public-api-list=main,__adapx_ada_match -S "$<" -o "$@"

$(BUILD)/exception_runtime.bc: exception_runtime/exception_runtime.c Makefile
	mkdir -p "$(BUILD)"
	"$(APP_CLANG)" --target=$(GNAT_TARGET) -std=c17 -ffreestanding -fno-builtin \
		-fno-unroll-loops -Wall -Wextra -Wpedantic -Werror -Wconversion -Wshadow \
		-Wundef -O1 -emit-llvm -c "$<" -o "$@"

$(BUILD)/linked.bc: $(IR) Makefile
	"$(LLVM_LINK)" $(IR) -o "$@"

$(BUILD)/diagnostic.bc: $(DIAGNOSTIC_IR) Makefile
	"$(LLVM_LINK)" $(DIAGNOSTIC_IR) -o "$@"

$(BUILD)/boot.ll: $(BUILD)/sample_app.ll $(BUILD)/native_ipc.ll \
	$(BUILD)/storage_app.ll $(BUILD)/module_loader.ll \
	src/adapx_rt-machine.ads src/adapx_rt-processes.ads
$(BUILD)/diagnose.ll: $(BUILD)/adapx_rt-console.ll src/adapx_rt-processes.ads
$(BUILD)/native_ipc.ll: $(BUILD)/adapx_rt-console.ll $(BUILD)/adapx_rt-shared.ll \
	$(BUILD)/adapx_rt-launch.ll
$(BUILD)/adapx_rt-launch.ll: src/adapx_rt-processes.ads src/adapx_rt.ads
$(BUILD)/adapx_rt-shared.ll: src/adapx_rt-processes.ads src/adapx_rt.ads
$(BUILD)/sample_app.ll $(BUILD)/module_loader.ll: $(BUILD)/adapx_rt-console.ll
$(BUILD)/module_loader.ll: $(BUILD)/adapx_rt-module_control.ll
$(BUILD)/adapx_rt-module_control.ll: src/adapx_rt-processes.ads src/adapx_rt.ads
$(BUILD)/storage_app.ll: $(BUILD)/adapx_rt-console.ll $(BUILD)/adapx_rt-storage.ll
$(BUILD)/adapx_rt-storage.ll: $(BUILD)/adapx_rt.ll
$(BUILD)/adapx_rt-console.ll: $(BUILD)/adapx_rt-serial.ll
$(BUILD)/adapx_rt-serial.ll: src/adapx_rt.ads src/adapx_rt-serial_scheduling.ads

$(BUILD)/%.ll: src/%.adb src/%.ads Makefile
	mkdir -p "$(BUILD)"
	cd "$(BUILD)" && "$(GNAT_LLVM)" $(ADA_FLAGS) -I../src "../$<" -o "$(@F)"

clean:
	rm -rf "$(BUILD)"
