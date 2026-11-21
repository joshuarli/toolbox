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
