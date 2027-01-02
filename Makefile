# Makefile für den Code Guard: führt die Selbsttest-Suiten
# (tests/*/run.sh) in zwei Gruppen aus und endet mit Fehler, wenn eine
# Suite misslingt. rule-coverage prüft, ob jede Regel mindestens
# einen Verstoß-Fall hat.
SHELL := /bin/bash
GUARD ?= $(CURDIR)/claude/skills/code-quality/bin/code-guard

.PHONY: test test-main test-without-ports rule-coverage guard

test:
	+@$(MAKE) --no-print-directory -j2 --keep-going --output-sync=target test-main test-without-ports

# Nur die langsamen Suiten ohne Netzwerkports überlappen mit dem
# regulären Lauf. HTTP-Fixtures bleiben im selben seriellen Job.
test-main test-without-ports:
	@group_tmp=$$(mktemp -d) || exit 1; \
	trap 'rm -rf -- "$$group_tmp"' EXIT; \
	export TMPDIR="$$group_tmp"; \
	failed=0; \
	for script in tests/*/run.sh; do \
		name=$${script#tests/}; \
		name=$${name%/run.sh}; \
		case "$$name" in \
			check-gate-integrity|lane-test-plan) group=test-without-ports ;; \
			*) group=test-main ;; \
		esac; \
		[ "$$group" = "$@" ] || continue; \
		if [ "$$name" = "check-browser-audit" ]; then \
			nodemajor=$$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null); \
			if [ -z "$$nodemajor" ] || [ "$$nodemajor" -lt 20 ] 2>/dev/null; then \
				echo "ÜBERSPRUNGEN $$name: Node < 20"; \
				continue; \
			fi; \
		fi; \
		if bash "$$script"; then \
			echo "OK $$name"; \
		else \
			echo "FEHLER $$name"; \
			failed=1; \
		fi; \
	done; \
	[ $$failed -eq 0 ]

rule-coverage:
	bash tests/rule-coverage.sh --strict

guard:
	@exec "$(GUARD)" $(GUARD_ARGS)
