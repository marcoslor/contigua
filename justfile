# Contigua: rules, tiers, bundles and machine upkeep. Run `just` for the list.
# Test tiers and what "done" covers: docs/CONTRIBUTING.md.

set shell := ["bash", "-euo", "pipefail", "-c"]

# List the recipes.
default:
    @just --list

# Rules a script can see, on the lines this branch adds or changes.
rules:
    scripts/check-rules.sh --base "$(git merge-base HEAD main)"

# Every line the rules script knows, legacy ones included (counts; never fails).
rules-all:
    scripts/check-rules.sh --all

# The tools' own tests: no device, no boot, no Mac app.
tools-test:
    scripts/test-check-rules.sh
    bash scripts/test-gc-machine.sh
    python3 scripts/check-docs.py
    python3 -m unittest scripts/test_check_docs.py
    python3 scripts/test_supply_chain.py
    bash macos/scripts/test_nfr_filter.sh
    py="${PD_FAKE_TLS_PYTHON:-$(command -v python3.11 || command -v python3)}"; "$py" -m unittest discover -s tools/fakephone -p 'test_*.py'
    python3 tools/pdpathfault/test_close.py
    python3 tools/pdpathfault/test_script.py
    python3 tools/pdpathfault/test_udpfault.py
    python3 tools/stream-bench/test_bench.py
    python3 tools/stream-bench/test_phone.py
    bash tools/emulator/lib-test.sh
    bash tools/emulator/preflight-test.sh
    python3 tools/test_phone_install_check.py

# K1: Android build and unit tests (:core:test is the pure JVM part).
k1:
    cd android && ./gradlew -q :core:test :app:assembleDebug :app:testDebugUnitTest

# K1 lint.
k1-lint:
    cd android && ./gradlew -q :app:lintDebug

# K2: Mac build and unit tests.
k2:
    cd macos && swift build && swift test

# K2, core only: compile ContiguaCore and its tests without the app, then run them.
k2-core:
    cd macos && swift build --target ContiguaCoreTests && swift test --filter ContiguaCoreTests

# The non-functional gate (docs/NFR.md).
nfr:
    macos/scripts/nfr.sh

# E2E against the fake phone. `just e2e pair`, `just e2e all port="48000"`.
e2e check port="47980" profile="e2e":
    cd macos && PD_E2E_PORT={{port}} PD_E2E_PROFILE={{profile}} ./scripts/check-e2e.sh {{check}}

# E2E inside the macOS VM (real drawing and system registration).
vm-e2e check:
    macos/scripts/vm-e2e.sh {{check}}

# Build a Contigua.app bundle. `just bundle release`.
bundle variant="dev":
    macos/scripts/bundle.sh build/Contigua.app --variant {{variant}} --with-files

# Build and install the release bundle to /Applications.
install:
    macos/scripts/install.sh

# Show what machine cleanup would remove (dry run).
gc:
    scripts/gc-machine.sh

# Run the machine cleanup.
gc-apply:
    scripts/gc-machine.sh --apply

# Install the repository's git hooks.
install-hooks:
    scripts/install-hooks.sh
