# Contributing: tests, tiers and what "done" covers

The rules every change follows are in [AGENTS.md](../AGENTS.md). This page is the detail behind them.

## Toolchain and dependencies

- Android: JDK 17 and the Android SDK (platform 36, build-tools 36.0.0).
- Mac: Swift 6.4 with the macOS 27 SDK, deployment target macOS 26.
- Allowed dependencies: Android = Shizuku, androidx core/activity/lifecycle, Compose + Material 3 (BOM), and libdatachannel (with libjuice, usrsctp and plog) and Mbed TLS at the commits in `android/webrtc/versions.txt`, whose licences travel in the app (`assets/licenses/webrtc.txt`); macOS = system frameworks plus the Apple SwiftPM packages in `macos/Package.swift` (swift-nio, swift-nio-ssl, swift-certificates, swift-asn1; swift-collections arrives with swift-nio and `Package.resolved` keeps it at 1.1.4); web = TypeScript to check types, esbuild to build and Playwright to test, and no package in the page itself; `meet/` = Go's standard library; tools = Python 3.9 standard library plus ffmpeg and dns-sd.
- The Android build needs NDK 29.0.14206865, CMake and Ninja for `android/webrtc` (`sdkmanager --install "ndk;29.0.14206865"`). It builds the library from pinned sources once and keeps it in `~/.cache/contigua/webrtc`; `-Pcontigua.abis=arm64-v8a` builds one ABI. `-Pcontigua.page=<host>` and `-Pcontigua.meet=<origin>` build the app for a page and server of your own (MEET.md).
- Non-Xcode dev tools: `mise.toml` pins JDK 17 (`temurin-17`), Python 3.12, `just` and `gitleaks` (the version CI scans with), and `mise install` sets them up in one command. Xcode and the Android SDK stay platform-managed.

## Test tiers, cheapest first

A check runs in the cheapest tier that can see the defect.

| Tier | What | Command |
| --- | --- | --- |
| 0 | Rules a script can see | `scripts/check-rules.sh --base $(git merge-base HEAD main)` |
| 0 | Debt ratchets (rule counts, uncited spec rows, quarantined tests) | `scripts/check-ratchets.sh --base $(git merge-base HEAD main)` |
| 0 | Diff-scoped formatting and AST lint | `scripts/check-format.sh --base $(git merge-base HEAD main)` |
| 1 | K1, Android unit tests (`:core:test` alone is the pure JVM part, without AGP or Robolectric) | `cd android && ./gradlew -q :core:test :app:assembleDebug :app:testDebugUnitTest` |
| 1 | K2, Mac unit tests | `cd macos && swift build && swift test` |
| 1 | The web client's core (Node 24 or later runs the TypeScript as it is) | `cd web && npm ci && npm run check && npm test` |
| 2 | The built page in a browser (`BROWSER=chrome`, `firefox` or `webkit`; needs Go, Chrome and `npx playwright install`) | `cd web && npm run build && npm run e2e` |
| 4 | A real browser and the phone's real app on the emulator | `bash tools/emulator/web.sh` (its header says what to build first) |
| 1 | The introduction server | `cd meet && go vet ./... && go test -race ./...` |
| 1 | The MCP behavioral eval, offline | `python3 -m unittest discover -s tools/mcp-eval -p 'test_*.py'` |
| 2 | Mac e2e against the fake phone | `cd macos && PD_E2E_PORT=<port> PD_E2E_PROFILE=<profile> ./scripts/check-e2e.sh <check>` |
| 3 | A macOS VM, for real drawing and system registration | `macos/scripts/vm-e2e.sh <check>` |
| 4 | The emulator | `tools/emulator/` |
| 5 | The real phone and Mac | the maintainer |

K2 has two test targets. `ContiguaCoreTests` covers the pure `ContiguaCore` library (`macos/Sources/ContiguaCore`: wire codec, state machines, MCP and UI-tree logic, policies; Foundation-level imports only) and depends on nothing else; `ContiguaTests` covers what needs the `Contigua` app module (controllers, sessions, AppKit views). While editing the core, `just k2-core` (`swift test --filter ContiguaCoreTests`) is the fast loop: after a core edit it rebuilds only the core before running its tests. "Done" still runs both targets (`swift build && swift test`).

**What CI runs** on every pull request and push to `main` (`.github/workflows/`): tier 0 (`rules`), a secret scan of the new commits (`secrets`), and `tools`: a `bash -n` and Python 3.9 syntax pass over every tracked script, the tool unit tests (`tools/**/test_*.py`, `macos/scripts/test_stats_summary.py`) and the script self-tests (`scripts/test-check-rules.sh`, `scripts/test-gc-machine.sh`, `tools/emulator/*-test.sh`, `macos/scripts/install_test.sh`, `macos/scripts/test_nfr_filter.sh`, `tools/fakephone/test_selfcheck.sh`). When `android/**`, `docs/PROTOCOL.md` or deckctl changes, `k1` runs K1 (the screenshots verify), `:app:lintDebug` and an unsigned `:app:assembleRelease`, and `interop` runs `tools/fakephone/test_c4_interop.sh`. When `web/**`, `protocol/**` or `meet/**` changes, `web` checks the types, runs the core's tests and builds the page, and `page` runs its e2e in Chrome and Firefox on Linux and in WebKit on macOS. When `macos/**`, `protocol/**`, `VERSION` or `docs/UX.md` changes, `Mac` runs `k2` on `macos-26`, builds the 3-extension app bundle (`bundle`), and tracks Swift 6 strict concurrency warnings (`strict-concurrency`). A new tool test is added to `ci.yml` in the same commit. Every other tier runs on a developer's Mac.

The tier 2 and 3 checks live in `macos/scripts/e2e/<surface>.sh` (`check_<name>`), on the harness in `macos/scripts/e2e/lib.sh`; `check-e2e.sh` is only the entrypoint and `e2e-checks.sh` the list of names. `bash macos/scripts/test_e2e_structure.sh` proves that layout without a build.

`scripts/check-docs.py` (Tier 0, in CI's `tools` job; proved by `python3 -m unittest scripts/test_check_docs.py`) refuses a relative link that does not resolve, a design doc without its status banner, and one row ID naming more than one requirement row — twice in one spec or in two specs (`CONV-*` rows repeat by design, since every surface spec answers each convention).

E2E runs one check at a time; `all` is a rare final gate. On a developer's Mac, e2e runs quiet: never `PD_E2E_VISIBLE=1` or the real pointer.

Tier 0 is `scripts/check-rules.sh`, proved by `scripts/test-check-rules.sh`. `scripts/test_supply_chain.py` proves `mise.toml` and 40-hex SHA workflow pins; `just tools-test` and CI run it. Besides the Swift, privacy, key and shortcut rules it checks, on the lines a change adds:

- **R-TEST-2:** a Mac test opens defaults and profiles only through `macos/Tests/ContiguaTests/TestDefaultsSupport.swift` (`makeIsolatedDefaults`, `makeIsolatedSuite`, `makeIsolatedProfile`; `IsolatedDefaults` outside an XCTestCase). A direct `UserDefaults(suiteName:)` or `Profile(name:)` writes `~/Library/Preferences/<suite>.plist`, and `removePersistentDomain` does not take it away: cfprefsd writes the emptied domain back after the test process exits. A line that never opens defaults (a profile read only for its name) says so with `// defaults-cleaned: <reason>`.
- **R-SPEC-1:** a `[PREFIX-N]` tag in a test or e2e check (Mac and Android tests, `macos/scripts/*e2e*.sh`, `tools/emulator/*.sh`) is a requirement row `| PREFIX-N |` in `docs/specs/*.md`, `CONVENTIONS.md` included.

`scripts/install-hooks.sh` installs the pre-commit hook that runs the Tier 0 gates against `HEAD`: rules (blocking), ratchets and format. `scripts/check-ratchets.sh --update-baseline` records today's counts after they drop; a ceiling never rises. Swift formatting and AST linting use the `swift format` bundled with Apple Swift 6.x and the repository's `.swift-format`, so no formatter dependency is added; `scripts/check-format.sh --fix` rewrites only the changed Swift files. Kotlin uses `ktlint` only when it is already on `PATH`, and skips with a note otherwise.

## Test rules

- **A reported bug gets a test first:** a check that fails on the current code and passes with the fix, with both runs in the report.
- **Visual-only fixes** are proved with before and after captures of the real render, in dark and light, not with new UI tests.
- **Drive the real control:** proving a button, menu, shortcut or gesture goes through the person's path (click, menu item, key event). Debug verbs are for setup and reading state.
- **NFRs are tested like features:** limits live only in `docs/NFR.md` and `macos/scripts/nfr-limits.json`. Run `macos/scripts/nfr.sh` on any UI or protocol change. Protocol loops are tested against a peer that keeps the connection open.
- **The maintainer signs off** any change to a product default, an NFR limit or a check's strictness, and any new suppression. A check you believe is wrong changes in its own commit, with the measured reason.
- A test that waits has its own bound (a test timeout or a bounded await).
- The fake phone has no real encoder and skips the shell server, so picture and server-path bugs need the emulator.

## Keeping the Mac clean

Tests, e2e runs and agents leave state behind; nothing here may touch the person's own Contigua.

- `scripts/install-hooks.sh` installs a git pre-commit hook for the checkout and all its worktrees. It runs `scripts/check-rules.sh --base HEAD` and blocks a failing commit, then prints a reminder, never a block, when the Mac holds more than 15 worktrees or 50 leaked test plists.
- `scripts/gc-machine.sh` removes what was left: clean worktrees and local branches merged into `main` with no open pull request, leaked test plists, test profile folders (`Contigua-<label>-<8 hex>`), old test-defaults and e2e temp folders, old `.agent/` scratch (`--days N`, default 7), test app registrations, and stale worktree entries. It also reports ghost display profiles. It runs as a dry run unless you pass `--apply`, and it removes only what its allow-list names (see the script's header). The person's app, profile folder and defaults, harness profiles, `~/.t3/worktrees`, dirty worktrees, unmerged branches and open-PR branches always stay. `scripts/test-gc-machine.sh` proves it against a fake home.
- Agents editing through Claude Code get `scripts/check-rules.sh` findings for the file they just changed (`.claude/settings.json` runs `scripts/claude-hook-check-rules.sh` after each edit).

## Done means every surface

The commonest defect is a change that works only on the tested path. A report says how each entry was handled; "n/a" counts, silence doesn't.

- **Entry points:** menus and shortcuts, the menu-bar panel, the Deck and its popover, the stream bar, Shortcuts/App Intents, MCP tools, the debug-input route and auto-open at launch, all through one shared function.
- **Apps:** Mac, phone, File Provider and Share extensions. A wire change touches PROTOCOL.md, the phone, the Mac and the fake phone together.
- **Phones and states:** 0, 1 and 2+ phones; connecting, connected, offline, screen off or locked, unsupported (disabled with a reason).
- **Reverse states:** every way in has a visible way out.
- **Docs:** rewrite whatever the change makes inaccurate; don't append.

## Versions and releases

- **SemVer, 0.x.** One version covers the phone app and the Mac app, because they ship together. It lives in one file, `VERSION` at the repo root. `android/app/build.gradle.kts` (`versionName`) and `macos/scripts/bundle.sh` (the app and its extensions) read it, so a bump is one edit. `bundle.sh` writes the value into each bundled `Info.plist`; the checked-in extension plists keep a plain `0.1.0` that is only a default. The Android `versionCode` is separate and the maintainer bumps it.
- **The wire protocol has its own version,** an integer (`v` in `hello`), separate from the app version. It is documented in [PROTOCOL.md](PROTOCOL.md) under "Versioning".
- **Trunk-based.** Short branches, a pull request into protected `main`.
- **A release is a tag `vX.Y.Z`** with GitHub release notes.
- **Release APKs are signed by the maintainer.** `./gradlew :app:assembleRelease` signs when `CONTIGUA_KEYSTORE` (the keystore path), `CONTIGUA_KEYSTORE_PASSWORD`, `CONTIGUA_KEY_ALIAS` and `CONTIGUA_KEY_PASSWORD` are set, and leaves the APK unsigned otherwise. The keystore is never in the repository. A build from source is debug-signed, so it cannot update an installed release build; uninstall first.
- **No backward compatibility during the alpha.** A wire or storage change may break older builds; it is still documented.

## Process

- Work starts from an issue that states the goal and the checks that prove it.
- Small steps, one commit per finished step, checks green before each commit.
- A pull request leads with the outcome, then the check output. A "done" claim without check output is not reviewed.
- The maintainer bumps the Android `versionCode`, ticks ROADMAP boxes and merges. A merge closes its issue with `Fixes #N`.
- Spec changes go through `.agents/skills/spec-review/SKILL.md`.
- A feature that needs something the project doesn't have (a Developer ID, SIP off) lives on `feature/<name>`, off `main`. Today: `feature/camera`, `feature/direct-link`.
