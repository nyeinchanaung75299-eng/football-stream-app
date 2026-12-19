FLUTTER ?= flutter

.PHONY: test test-node test-python test-flutter test-db quality-guards format-check

test: test-node test-python test-flutter test-db

test-node:
	node --test scripts/test_*.mjs

test-python:
	@set -e; for test in scripts/test_*.py; do python3 "$$test"; done

test-flutter:
	cd admin_app && $(FLUTTER) pub get && $(FLUTTER) test
	cd user_app && $(FLUTTER) pub get && $(FLUTTER) test

test-db:
	bash scripts/test_database_security.sh

quality-guards:
	python3 scripts/check_test_wiring.py
	python3 scripts/check_quality_ratchets.py

# Quality-36: reports formatting drift; becomes blocking in CI after the
# one-time repo-wide `dart format` commit (docs/QUALITY_GATES.md).
format-check:
	cd admin_app && dart format --output=none --set-exit-if-changed lib test
	cd user_app && dart format --output=none --set-exit-if-changed lib test
