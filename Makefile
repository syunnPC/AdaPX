# SPDX-License-Identifier: Apache-2.0

CARGO ?= cargo
CMAKE ?= cmake
CTEST ?= ctest
GPRBUILD ?= gprbuild
GNATPROVE ?= gnatprove
LEAN ?= lean

define run_cargo
@set -eu; \
	build_dir=$$(pwd -P); \
	cargo_home=$${CARGO_HOME:-$${HOME:+$$HOME/.cargo}}; \
	cargo_home=$${cargo_home:-$${USERPROFILE:+$$USERPROFILE/.cargo}}; \
	case "$$cargo_home" in \
		""|/*|?:/*|?:\\*) ;; \
		*) cargo_home="$$build_dir/$$cargo_home" ;; \
	esac; \
	separator=$$(printf '\037'); \
	flags=$${CARGO_ENCODED_RUSTFLAGS-}; \
	if [ "$${CARGO_ENCODED_RUSTFLAGS+x}" != x ]; then \
		set -f; \
		for flag in $${RUSTFLAGS-$${CARGO_BUILD_RUSTFLAGS-}}; do \
			flags="$${flags:+$$flags$$separator}$$flag"; \
		done; \
	fi; \
	flags="$${flags:+$$flags$$separator}--remap-path-prefix=$$build_dir=."; \
	if [ -n "$$cargo_home" ]; then \
		flags="$$flags$$separator--remap-path-prefix=$$cargo_home/registry/src=cargo-registry"; \
	fi; \
	CARGO_ENCODED_RUSTFLAGS="$$flags" $(CARGO) $(1)
endef

.PHONY: all host host-release compiler guest run check prove

all: host compiler

host:
	$(GPRBUILD) -p -s -P bridge/adapx.gpr
	$(call run_cargo,build --locked --manifest-path host/Cargo.toml)

host-release:
	$(GPRBUILD) -p -s -P bridge/adapx.gpr
	$(call run_cargo,build --release --locked --manifest-path host/Cargo.toml)

compiler:
	$(CMAKE) -S compiler -B compiler/build
	$(CMAKE) --build compiler/build

guest: compiler
	$(MAKE) -C guest

run: host
	host/target/debug/adapx-host --serial-boot guest/adapx-rt.bin

check: all
	$(GPRBUILD) -p -s -P core/gdp_tests.gpr
	core/obj/tests/gdp_tests
	$(MAKE) -C bridge/tests test
	$(call run_cargo,test --locked --manifest-path host/Cargo.toml -- --include-ignored)
	$(CTEST) --test-dir compiler/build --output-on-failure
	$(MAKE) -C firmware check
	$(MAKE) -C guest check

prove:
	$(GNATPROVE) -P core/gdp.gpr -U -j0
	$(MAKE) -C guest prove
	$(LEAN) formal/GDP.lean
	$(LEAN) formal/Window0.lean
