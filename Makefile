# The checks of CI, one target each. They need `agentica` on PATH (the release
# pinned in .github/workflows/ci.yml) and python3.

JOBS ?= 4

# Named so that nothing else under the root is read.
SOURCES = agc_redis_s.agc src test

.PHONY: install check fmt-check lint purity test integration bench

# Fetches the packages of agentica.lock into deps/. The stamp makes it a no-op
# until the lock changes. With a warm cache `agentica install` needs no network.
install: deps/.installed

deps/.installed: agentica.lock
	@agentica install
	@touch deps/.installed

check: purity install
	@agentica check $(SOURCES)
	@$(MAKE) --no-print-directory lint

lint:
	@agentica lint --strict $(SOURCES)

fmt-check:
	@agentica fmt --check $(SOURCES)

# Every folder of src/ except src/server is pure (tools/check_purity.py).
purity:
	@python3 tools/check_purity.py

test: install
	@agentica test --jobs $(JOBS) test
	@cd tools && python3 -m unittest -q

# The tests start and stop their own server processes.
integration:
	@cd integration && python3 -m unittest discover -s . -v

# redis-benchmark against this server and a Redis already running on
# 127.0.0.1:$(REDIS_PORT), the same flags (tools/bench.py); under a minute.
bench:
	@test -n "$(REDIS_PORT)" || { echo "usage: make bench REDIS_PORT=<port of a running Redis>"; exit 2; }
	@python3 tools/bench.py --redis-port $(REDIS_PORT)
