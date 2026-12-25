.PHONY: build go py cpp test run bench bench-compare clean docs

build: go py cpp

go:
	cd fetcher_go && go build -o bin/fetcher ./cmd/fetcher

py:
	cd orchestrator_py && uv sync

# First configure downloads/builds Conan deps (simdjson, zstd, libdeflate, catch2): ~2 min.
cpp:
	cd json_encoder_cpp && cmake --preset release && cmake --build --preset release

test:
	cd fetcher_go && go vet ./... && go test ./...
	cd json_encoder_cpp && ctest --preset release
	cd orchestrator_py && uv run pytest -q

run: build
	uv run --project orchestrator_py polyglot run

# Reuses data/bench/corpus when present: the 1-day corpus is ~1.9 GB to download.
bench: build
	uv run --project orchestrator_py polyglot bench --impl cpp \
		$$([ -d data/bench/corpus/gharchive ] && echo --reuse-corpus)

# Python baseline + C++ generic on 2 hours (full flatten is ~1.7× raw: a whole day won't fit the budget).
bench-compare: build
	uv run --project orchestrator_py polyglot bench --impl python cpp-generic cpp --max-chunks 2 \
		$$([ -d data/bench/corpus/gharchive ] && echo --reuse-corpus)

clean:
	rm -rf data fetcher_go/bin

# Docs site (MkDocs Material) from docs/ into site/. `mkdocs serve` for a live preview.
docs:
	uvx --with mkdocs-material mkdocs build --strict
