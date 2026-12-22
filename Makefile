FLUTTER ?= flutter
PYTHON ?= python3

# Q2-34/Q3-24/Q-25: local/CI parity. `make test` = node+python+flutter+db
# + format-check + coverage floors (test-flutter). Known remaining
# differences from CI PR gate: CI also runs security scanners
# (gitleaks/CodeQL/ktlint/deno), iOS simulator, web boot smoke, APK
# builds and size budgets on built artifacts; `make quality-guards`
# checks repo assets only (--assets), CI checks APK/web bundles in
# their build jobs. Everything else uses the same commands.
# CI PR gate splits the same suites across jobs (quality-guards, app jobs,
# check-database) for parallelism -- same commands, not same job layout. CI calls these entry points (Verify Apps
# quality-guards job, Security Scan; see docs/QUALITY_GATES.md)
# so "passes locally, fails CI" cannot come from divergent invocations.
# Each test target first checks the toolchain it needs (CI pins:
# Node 24.22.3, Python 3.12, Flutter 3.50.3).

.PHONY: test test-node test-python test-flutter test-db quality-guards \
	coverage-floor toolchain-check lint-python deno-check format format-check

test: test-node test-python test-flutter format-check test-db

toolchain-check:
	$(PYTHON) scripts/check_toolchain.py

test-node:
	$(PYTHON) scripts/check_toolchain.py node
	node --test scripts/test_*.mjs

# Same discovery semantics as CI (unittest discover per pattern), not
# "run each file as a script": a test file that only passes as __main__
# is a parity bug this target now catches locally.
test-python:
	$(PYTHON) scripts/check_toolchain.py python
	$(PYTHON) -m unittest discover -s scripts -p 'test_*.py'

test-flutter:
	$(PYTHON) scripts/check_toolchain.py flutter
	cd packages/nca_shared && $(FLUTTER) pub get --enforce-lockfile && $(FLUTTER) analyze --no-fatal-infos && $(FLUTTER) test
	cd admin_app && $(FLUTTER) pub get --enforce-lockfile && $(FLUTTER) analyze --no-fatal-infos && bash ../scripts/run_admin_coverage_chunks.sh . && $(PYTHON) ../scripts/check_coverage_floor.py --app admin_app coverage/lcov.info
	cd user_app && $(FLUTTER) pub get --enforce-lockfile && $(FLUTTER) analyze --no-fatal-infos && $(FLUTTER) test --coverage && $(PYTHON) ../scripts/check_coverage_floor.py --app user_app coverage/lcov.info

test-db:
	$(PYTHON) scripts/check_toolchain.py docker
	bash scripts/test_database_security.sh

# Run every guard and report all failures, not just the first.
quality-guards:
	@status=0; \
	for guard in check_test_wiring check_quality_ratchets check_docs \
		check_test_support_parity check_no_live_network_tests \
		check_workflow_gates check_localisation check_size_budgets \
		check_pubspec_parity check_duplicate_lib_ratchet; do \
		if [ "$$guard" = check_size_budgets ]; then \
			$(PYTHON) scripts/$$guard.py --assets || status=1; \
		else \
			$(PYTHON) scripts/$$guard.py || status=1; \
		fi; \
	done; \
	exit $$status

# Q2-08: fail-closed -- missing lcov (e.g. segfault fallback run without
# --coverage) fails instead of skipping. Floors: scripts/coverage_floors.json.
coverage-floor:
	$(PYTHON) scripts/check_coverage_floor.py --app admin_app admin_app/coverage/lcov.info
	$(PYTHON) scripts/check_coverage_floor.py --app user_app user_app/coverage/lcov.info
	$(PYTHON) scripts/check_coverage_floor.py --app nca_shared packages/nca_shared/coverage/lcov.info

# Same as Security Scan (Q3-4/Q3-24): E9/F blocking + backlog ratchet.
lint-python:
	$(PYTHON) scripts/check_toolchain.py ruff
	ruff check scripts --select E9,F
	$(PYTHON) scripts/check_ruff_ratchet.py

deno-check:
	$(PYTHON) scripts/check_toolchain.py deno
	@set -e; for fn in supabase/functions/*/index.ts; do echo "deno check $$fn"; deno check "$$fn"; done

format:
	cd admin_app && dart format lib test
	cd user_app && dart format lib test
	cd packages/nca_shared && dart format lib test

# Quality-36: reports formatting drift; becomes blocking in CI after the
# one-time repo-wide `dart format` commit (docs/QUALITY_GATES.md).
format-check:
	cd admin_app && dart format --output=none --set-exit-if-changed lib test
	cd user_app && dart format --output=none --set-exit-if-changed lib test
	cd packages/nca_shared && dart format --output=none --set-exit-if-changed lib test
