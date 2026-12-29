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

DISK_CHECKS := disk-io disk-safety disk-contract disk-workloads disk-integrity disk-shred
.PHONY: $(DISK_CHECKS)
$(DISK_CHECKS):
	bootstrap/buildlib-tasks scripts/disk_checks.xsh $@

.PHONY: movies-check
movies-check:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/movies-check; \
	bootstrap/xsh-products .work/tmp/movies-check/provenance.json > .work/tmp/movies-check/products.env; \
	. .work/tmp/movies-check/products.env; \
	"$$XSHT" check xsh/movies/probe.xsh xsh/movies/scan.xsh xsh/movies/merge.xsh xsh/movies/publish.xsh xsh/movies/movies.xsh xsh/movies/tests/probe_test.xsh xsh/movies/tests/scan_test.xsh xsh/movies/tests/merge_test.xsh xsh/movies/tests/publish_test.xsh xsh/movies/crop.xsh xsh/movies/tests/crop_test.xsh xsh/movies/mkv.xsh xsh/movies/tests/mkv_test.xsh xsh/movies/loudnorm.xsh xsh/movies/tests/loudnorm_test.xsh xsh/movies/library.xsh xsh/movies/library_text.xsh xsh/movies/tests/library_test.xsh xsh/movies/quality.xsh xsh/movies/tests/quality_test.xsh xsh/movies/verified.xsh xsh/movies/tests/verified_test.xsh xsh/movies/prepare.xsh xsh/movies/tests/prepare_test.xsh xsh/movies/encode.xsh xsh/movies/tests/encode_test.xsh; \
	(cd xsh/movies && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .)

.PHONY: bench-check
bench-check:
	@set -eu; \
	root=$$PWD; \
	mkdir -p .work/tmp/bench-check; \
	bootstrap/xsh-products .work/tmp/bench-check/provenance.json > .work/tmp/bench-check/products.env; \
	. .work/tmp/bench-check/products.env; \
	"$$XSHT" check bench/cli_startup.xsh bench/bench.xsh bench/tests/cli_startup_test.xsh; \
	(cd bench && DL_XSH="$$XSH" TMPDIR="$$root/.work/tmp" "$$XSHT" test .)

.PHONY: clean
clean:
	@for artifact in ./.pytest_cache ./.ruff_cache; do \
	  if test -L "$$artifact" || { test -e "$$artifact" && ! test -d "$$artifact"; }; then \
	    printf 'make clean: %s must be a local build directory\n' "$$artifact" >&2; exit 1; \
	  fi; \
	done
	rm -rf -- ./.pytest_cache ./.ruff_cache
