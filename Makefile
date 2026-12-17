FLUTTER ?= flutter

.PHONY: test test-node test-python test-flutter test-db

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
