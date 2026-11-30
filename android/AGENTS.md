# Android code

- **Pure core:** `proto/`, `server/Session`, `server/Server`, `SendQueue` and the interfaces in `server/Platform.kt` have no Android imports. That is what lets K1 run on the JVM and `:app:c4Harness` drive the real `Session` against `tools/fakephone`, with no device and no Shizuku.
- **Shell:** `DeckForegroundService` binds the Shizuku user service (`DeckService`, UID 2000) and pushes the paired clients over AIDL. `versionCode` in `android/app/build.gradle.kts` is the daemon's version marker: the maintainer bumps it before a device install or release, or the old service stays bound.
- **The phone stays locked:** never unlock it, dismiss the keyguard or change phone settings, and never set system decorations on a `VirtualDisplay` — on One UI that poisons `SysUiState` and the phone's back gesture dies until reboot.
- **Dependencies:** Shizuku, androidx core/activity/lifecycle, Compose + Material 3 (BOM) and `play-services-code-scanner` only. Ask before adding one.
- **Tests:** `PathTlsJoinTest` needs Conscrypt's native library; `BackpressureStallTest` and the backpressure cases in `SessionTest` assume Linux socket behaviour. `ui/ScreenshotTest` is Robolectric + Roborazzi on the JVM (verifies against `app/src/test/screenshots/` by default; rewrite with `-Proborazzi.record=true`, or `-Proborazzi.compare=true` for diffs).
- **Logs:** ids, counts, sizes, states, durations and error codes only — never user text, app/file/phone names, paths or key material (`R-PRIV-1`, `R-KEY-2`). `scripts/check-rules.sh` checks the lines a change adds.
- **State machines:** every mode, retry and lifecycle is one pure `(state, event) -> (state, actions)` with exhaustive cases and every transition tested.
- **Specs:** behaviour lives in `docs/specs/<surface>.md`. A change updates its row in the same commit, and its test names the ID. A missing requirement is marked `[NEEDS CLARIFICATION]` and asked, not invented.

Build, tests and the C4 harness: `android/README.md`. Tiers and what "done" covers: `docs/CONTRIBUTING.md`.
