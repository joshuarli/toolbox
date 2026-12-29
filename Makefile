.DEFAULT_GOAL := lint
DISK_CHECKS := disk-io disk-safety disk-contract disk-workloads disk-integrity disk-shred
CHECKS := movies-check bench-check $(DISK_CHECKS)

.PHONY: lint test clean $(CHECKS)

test: $(CHECKS)

lint clean $(CHECKS):
	bootstrap/buildlib-tasks scripts/checks.xsh $@
