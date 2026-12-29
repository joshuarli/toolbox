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

.PHONY: disk-contract
disk-contract:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/disk-contract; \
	bootstrap/xsh-products .work/tmp/disk-contract/provenance.json > .work/tmp/disk-contract/products.env; \
	. .work/tmp/disk-contract/products.env; \
	"$$XSHT" check xsh/disk/model.xsh xsh/disk/disk.xsh xsh/disk/tests/model_test.xsh; \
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
