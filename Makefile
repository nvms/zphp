PKG_CONFIG_PATH := /opt/homebrew/opt/mysql-client/lib/pkgconfig:/opt/homebrew/opt/libpq/lib/pkgconfig:/opt/homebrew/opt/openssl@3/lib/pkgconfig:/opt/homebrew/opt/curl/lib/pkgconfig:/opt/homebrew/opt/icu4c@77/lib/pkgconfig:/opt/homebrew/opt/icu4c/lib/pkgconfig:/opt/homebrew/opt/gmp/lib/pkgconfig:/opt/homebrew/opt/gd/lib/pkgconfig:/opt/homebrew/opt/libsodium/lib/pkgconfig:/opt/homebrew/opt/openldap/lib/pkgconfig:$(PKG_CONFIG_PATH)
export PKG_CONFIG_PATH

.PHONY: build
build: ## Build zphp (Debug; ~30x slower than release due to Zig's debug allocator stack-trace capture). use `make release` for benchmarking. ZIG_FLAGS adds build options such as -Dextension=path.c
	zig build $(ZIG_FLAGS)

.PHONY: release
release: ## Build zphp in ReleaseFast (no debug allocator overhead). prefer for any perf-sensitive run; for testing zphp's actual PHP-execution speed
	zig build -Doptimize=fast $(ZIG_FLAGS)

.PHONY: test
test: ## Run zig unit tests
	zig build test
	tests/fast_loop_isolation

.PHONY: compat
compat: build ## Run PHP compatibility tests (requires PHP 8.6)
	python3 ./tests/compat_runner_test
	python3 ./tests/asymmetric_declaration_validation_test
	./tests/run

.PHONY: pdo
pdo: build ## Run PDO driver tests
	./tests/pdo_test

.PHONY: examples
examples: build ## Run example project tests (requires PHP 8.6)
	./tests/examples_test

.PHONY: bench
bench: ## Run runtime benchmarks (ReleaseFast)
	zig build -Doptimize=fast
	./benchmarks/runtime/run

.PHONY: bench-compare
bench-compare: ## Time this tree against its merge base with main on this machine (ReleaseFast, interleaved); pass BASE=<ref> to pick the base
	python3 ./benchmarks/compare $(if $(BASE),--base $(BASE),)

.PHONY: workers fuzz
workers: build ## Run the worker pool suite (tests/workers/run)
	./tests/workers/run

fuzz: build ## Mutation-fuzz the pipeline and decoders on the Debug build (FUZZ_SECONDS per fuzzer, default 120)
	python3 ./tests/fuzz/run all $(or $(FUZZ_SECONDS),120)

.PHONY: ext
ext: build ## Run extension API tests (builds tests/extensions/demo.c with zig cc; STATIC=1 also builds a zphp with it compiled in, BENCH=1 prints call overhead)
	./tests/extensions/run

.PHONY: php-metadata
php-metadata: build ## Regenerate native parameter lists and serialization rules from php's reflection (run with the targeted php on PATH after adding natives or classes)
	python3 scripts/gen-php-metadata

.PHONY: php-method-order
php-method-order: ## Regenerate the declaration order of internal classes' methods, from the php release's stubs (run when src/php_version.zig moves)
	python3 scripts/gen-php-method-order

.PHONY: php-deprecations
php-deprecations: ## Regenerate the internal functions, methods and constants php marks #[\Deprecated], from the php release's stubs (run when src/php_version.zig moves)
	python3 scripts/gen-php-deprecations

.PHONY: php-intlchar
php-intlchar: ## Regenerate IntlChar's class constants from the php release's ext/intl/uchar/uchar_arginfo.h (run when src/php_version.zig moves)
	python3 scripts/gen-intlchar-constants

.PHONY: mb-encodings
mb-encodings: ## Regenerate mbstring's encoding names, MIME names and aliases from a php with mbstring
	python3 scripts/gen-mb-encodings

.PHONY: html-tables
html-tables: ## Regenerate the html entity and charset tables from php's ext/standard/html_tables.h (run when src/php_version.zig moves)
	python3 scripts/gen-html-tables

.PHONY: jis-tables
jis-tables: ## Regenerate mbstring's JIS X 0208 tables for Shift_JIS from php's ext/mbstring (run when src/php_version.zig moves)
	python3 scripts/gen-jis-tables

.PHONY: mb-tables
mb-tables: ## Regenerate mbstring's conversion, case and width tables from php's ext/mbstring (run when src/php_version.zig moves)
	python3 scripts/gen-mb-tables

.PHONY: hash-tables
hash-tables: ## Regenerate the hash algorithms' constant tables from php's ext/hash (run when src/php_version.zig moves)
	python3 scripts/gen-hash-tables
	zig fmt src/stdlib/hash_tables_generated.zig

.PHONY: php-grammar
php-grammar: ## Regenerate php's parser tables, used to word syntax errors as php does (run when src/php_version.zig moves)
	python3 scripts/gen-php-grammar

.PHONY: ini
ini: build ## Run php.ini loading tests (--ini, ZPHP_INI, -d, serve isolation, extension= lines)
	./tests/ini_test

.PHONY: soak
soak: ## Run the memory soak (ReleaseFast): a string-heavy loop must hold a flat RSS
	zig build -Doptimize=fast
	python3 ./tests/memory_soak

.PHONY: bench-macro
bench-macro: ## Track real-app perf vs php (WordPress + Laravel harnesses, ReleaseFast)
	zig build -Doptimize=fast
	./benchmarks/macro/run

.PHONY: laravel
laravel: build ## Run Laravel compatibility tests (requires PHP 8.6 + composer)
	./tests/laravel/run

.PHONY: symfony
symfony: build ## Run Symfony component and serve compatibility tests (requires PHP 8.6 + composer)
	./tests/symfony/run
	./tests/symfony/serve_run

.PHONY: all-tests
all-tests: test compat examples laravel ## Run all tests

.PHONY: docs
docs: ## Serve docs locally with live reload
	mdbook serve docs

.PHONY: clean
clean: ## Clean build artifacts
	rm -rf zig-out .zig-cache

.PHONY: help
help: ## Show help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(firstword $(MAKEFILE_LIST)) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[32m%-20s\033[0m %s\n", $$1, $$2}'
