# Android code

- Never set system decorations on a `VirtualDisplay`: on One UI that poisons `SysUiState`, and the phone's back gesture dies until reboot.
- Never bump `versionCode`. It is the Shizuku daemon's version marker, and the maintainer bumps it before a device install or release.
- `PathTlsJoinTest`, `BackpressureStallTest` and the backpressure cases in `SessionTest` need Linux, so judge them by CI, not by a run on a Mac.
- Re-record screenshot references (`-Proborazzi.record=true`) only when the change is meant to look different.
