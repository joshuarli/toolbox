.PHONY: lint test coverage

lint:
	uv run --locked ruff check src tests
	uv run --locked ty check

test:
	# joshuarli-pytest-parallel (dev dependency) auto-shards across cpu_count workers
	uv run --locked pytest

coverage:
	mkdir -p .work/coverage
	uv run --locked pytest -p no:parallel --cov=src/tool --cov-branch --cov-report=term --cov-report=json:.work/coverage/report.json

.PHONY: disk-io
disk-io:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/disk-io; \
	bootstrap/xsh-products .work/tmp/disk-io/provenance.json > .work/tmp/disk-io/products.env; \
	. .work/tmp/disk-io/products.env; \
	"$$XSHT" check xsh/disk/diskio.xsh xsh/disk/tests/diskio_test.xsh; \
	(cd xsh/disk && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .)

.PHONY: disk-safety
disk-safety:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/disk-safety; \
	bootstrap/xsh-products .work/tmp/disk-safety/provenance.json > .work/tmp/disk-safety/products.env; \
	. .work/tmp/disk-safety/products.env; \
	"$$XSHT" check xsh/disk/*.xsh xsh/disk/tests/*.xsh; \
	(cd xsh/disk && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .)

.PHONY: disk-workloads
disk-workloads:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/disk-workloads; \
	bootstrap/xsh-products .work/tmp/disk-workloads/provenance.json > .work/tmp/disk-workloads/products.env; \
	. .work/tmp/disk-workloads/products.env; \
	"$$XSHT" check xsh/disk/workloads.xsh xsh/disk/tests/workloads_test.xsh; \
	(cd xsh/disk && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .)

.PHONY: disk-integrity
disk-integrity:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/disk-integrity; \
	bootstrap/xsh-products .work/tmp/disk-integrity/provenance.json > .work/tmp/disk-integrity/products.env; \
	. .work/tmp/disk-integrity/products.env; \
	"$$XSHT" check xsh/disk/integrity.xsh xsh/disk/tests/integrity_test.xsh; \
	(cd xsh/disk && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .)

.PHONY: disk-shred
disk-shred:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/disk-shred; \
	bootstrap/xsh-products .work/tmp/disk-shred/provenance.json > .work/tmp/disk-shred/products.env; \
	. .work/tmp/disk-shred/products.env; \
	"$$XSHT" check xsh/disk/shred.xsh xsh/disk/backend.xsh xsh/disk/tests/shred_test.xsh; \
	(cd xsh/disk && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .)

.PHONY: disk-contract
disk-contract:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/disk-contract; \
	bootstrap/xsh-products .work/tmp/disk-contract/provenance.json > .work/tmp/disk-contract/products.env; \
	. .work/tmp/disk-contract/products.env; \
	"$$XSHT" check xsh/disk/*.xsh xsh/disk/tests/*.xsh; \
	(cd xsh/disk && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .); \
	XSH="$$XSH" uv run python xsh/disk/fixtures/check.py

.PHONY: clean
clean:
	@for artifact in ./.pytest_cache ./.ruff_cache; do \
	  if test -L "$$artifact" || { test -e "$$artifact" && ! test -d "$$artifact"; }; then \
	    printf 'make clean: %s must be a local build directory\n' "$$artifact" >&2; exit 1; \
	  fi; \
	done
	rm -rf -- ./.pytest_cache ./.ruff_cache
