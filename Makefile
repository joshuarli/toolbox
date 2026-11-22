.PHONY: lint test coverage sync-py

lint:
	uv run --locked ruff check src tests
	uv run --locked ty check

test:
	# joshuarli-pytest-parallel (dev dependency) auto-shards across cpu_count workers
	uv run --locked pytest

coverage:
	mkdir -p .work/coverage
	uv run --locked pytest -p no:parallel --cov=src/tool --cov-branch --cov-report=term --cov-report=json:.work/coverage/report.json

# Install the optional browser automation dependency.
sync-py:
	uv sync --extra browser

.PHONY: clean
clean:
	@for artifact in ./.pytest_cache ./.ruff_cache; do \
	  if test -L "$$artifact" || { test -e "$$artifact" && ! test -d "$$artifact"; }; then \
	    printf 'make clean: %s must be a local build directory\n' "$$artifact" >&2; exit 1; \
	  fi; \
	done
	rm -rf -- ./.pytest_cache ./.ruff_cache
