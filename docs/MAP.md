# Map: surfaces, files and checks

One row per living surface spec. `docs/specs/<surface>.md` is the requirement table; the
prefix is the ID space its checks name (`DECK-12`, `WIN-5`). Files are the main owners, not
every file; checks are the cheapest proof, run per [CONTRIBUTING.md](CONTRIBUTING.md).

| Surface | Spec & Prefix | Mac files | Android files | Checks |
|---|---|---|---|---|
| App windows | [app-windows.md](specs/app-windows.md) `WIN` | `macos/Sources/Contigua/AppWindow.swift`, `StreamWindow.swift`, `AppWindows.swift`, `WindowManager.swift`, `StreamChrome.swift`, `OpeningCover.swift` | `android/…/server/WindowStream.kt`, `WindowDevice.kt`, `WindowCap.kt`, `AndroidWindowObserver.kt`, `AndroidTaskMove.kt` | K2 `WindowChromeTests`, `WindowStyleTests`, `OpeningCoverTests`; K1 `ResizePlanTest`, `WindowCapTest`; e2e `chrome`, `resize`, `multiwin` |
| Phone controls | [controls.md](specs/controls.md) `CTRL` | `macos/Sources/Contigua/ControlsCore.swift`, `ControlsHost.swift`, `ControlIntent.swift` | `android/…/server/AndroidZen.kt`, `AndroidRinger.kt`, `AndroidVolume.kt`, `AndroidPower.kt`, `PanelHold.kt` | K2 `ControlsCoreTests`, `ControlsRealPathTests`; K1 `ZenControlTest`, `RingerControlTest`, `VolumeControlTest`; e2e `controls`, `focus`, `panel-edge` |
| Deck | [deck.md](specs/deck.md) `DECK` | `macos/Sources/Contigua/DeckViews.swift`, `DeckStart.swift`, `DeckGridScroll.swift`, `DeckSearch.swift`, `DeckRailInput.swift`, `RailLayout.swift`, `DeckWide.swift`, `DeckPlacement.swift` | `android/…/server/AndroidLauncher.kt`, `ShellPackages.kt`; `android/…/app/DeckState.kt` | K2 `DeckGridTests`, `DeckSearchTests`, `RailLayoutTests`, `DeckStartTests`; K1 `LauncherOverloadsTest`; e2e `deck`, `deckstart`, `deckrail`, `zoom` |
| Dock & shortcuts | [dock.md](specs/dock.md) `DOCK` | `macos/Sources/Contigua/DockApps.swift`, `DockMenu.swift`, `DockMessages.swift`, `PhoneAppIcon.swift`, `IconCache.swift` | `android/…/server/AppApk.kt`, `ShellPackages.kt` | K2 `DockAppsTests`, `DockMenuTests`, `DockShimAckTests`; K1 `IconSizesTest`; e2e `dock` |
| Phone files | [files.md](specs/files.md) `FILES` | `macos/Sources/Contigua/FilesBridge.swift`, `FilesCore.swift`, `FilesDomain.swift`, `FilesDomainController.swift`, `FilesReplica.swift`, `FilesChanges.swift`, `FilesViews.swift`, `FilesThumbQueue.swift`, `FilesWatchSet.swift`, `FsClient.swift` | `android/…/server/FsReader.kt`, `FsWriter.kt`, `FsView.kt`, `FsWatcher.kt`, `FsMutations.kt`, `FsThumbnailer.kt` | K2 `FilesCoreTests`, `FilesReplicaTests`, `FsClientTests`, `ThumbSchedulerTests`; K1 `FsViewTest`, `FsReaderTest`, `FsWriterTest`; e2e `files`, `files-bridge`, `files-write`, `files-watch`, `files-domain`, `files-thumbs` |
| Live updates | [live.md](specs/live.md) `LIVE` | `macos/Sources/Contigua/NotifyCenter.swift`, `PhonePanel.swift` | `android/…/app/NotifyEvents.kt`, `NotifyLiveThrottle.kt`, `NotifyImage.kt` | K2 `NotifyLiveMacTests`; K1 `NotifyLiveTest`; e2e `notify`, `notify-vm`, `notify-actions` |
| Automation (MCP) | [mcp.md](specs/mcp.md) `MCP` | `macos/Sources/Contigua/MCPServer.swift`, `MCPCore.swift`, `MCPToolHost.swift`, `MCPActMachine.swift`, `MCPWindowLedger.swift`, `MCPTools+Windows.swift`, `MCPTools+Screen.swift` | `android/…/server/UiTree.kt`, `UiAutomationTree.kt`, `AndroidInjector.kt`, `TextEntry.kt`, `UiPress.kt` | K2 `MCPServerTests`, `MCPToolHostTests`, `MCPCoreTests`; K1 `UiTreeTest`, `UiAutomationTreeTest`, `AndroidInjectorTest`; e2e `mcp` |
| Media | [media.md](specs/media.md) `MEDIA` | `macos/Sources/Contigua/NowPlaying.swift`, `AudioEngine.swift`, `AudioJitter.swift`, `AudioOutputMachine.swift` | `android/…/server/MediaScan.kt`, `AudioCapture.kt`, `AudioFollow.kt`; `android/…/app/MediaControl.kt` | K2 `AudioEngineTests`, `AudioJitterTests`, `AudioOutputMachineTests`; K1 `MediaDefaultsTest`, `AudioFollowTest`, `MediaControlTest`; e2e `media`, `audio`, `audiogap` |
| Menus | [menus.md](specs/menus.md) `MENU` | `macos/Sources/Contigua/MenuModel.swift`, `MenuMarks.swift`, `MenuCleanup.swift`, `MenuTrack.swift`, `MenuDump.swift`, `MenuBar.swift` | — (the Mac owns the menus) | K2 `MenuModelTests`, `MenuMarksTests`, `MenuCleanupTests`; e2e `menus` |
| Notifications | [notifications.md](specs/notifications.md) `NOTIFY` | `macos/Sources/Contigua/NotifyCenter.swift`, `NotifyCode.swift`, `NotifyClick.swift`, `NotifyAttachmentComposer.swift` | `android/…/app/PdNotificationListener.kt`, `PdNotificationBridge.kt`, `NotifyEvents.kt`; `android/…/server/NotifyGate.kt`, `NotifyOpen.kt` | K2 `NotifyMacTests`, `NotifyComposerTests`, `NotifyCodeTests`; K1 `NotifyGateTest`, `NotifySessionTest`; e2e `notify`, `notify-actions`, `notify-media` |
| Pairing | [pairing.md](specs/pairing.md) `PAIR` | `macos/Sources/Contigua/PairingSheets.swift`, `QRPairing.swift`, `PairingCodeV2.swift`, `IdentityV2.swift`, `TlsV2.swift`, `Profile.swift` | `android/…/app/PairingCode.kt`, `QrPairing.kt`; `android/…/e2ee/PairingCodeV2.kt`, `PhoneIdentity.kt`, `TlsExporter.kt` | K2 `PairingFlowTests`, `QRPairingTests`, `PairingCodeV2Tests`, `TlsV2Tests`; K1 `PairingCodeTest`, `PairingCodeV2Test`; e2e `qr`, `pair`, `gates`, `pairflow`, `tls` |
| Phone controls in the panel | [panel.md](specs/panel.md) `PANEL` | `macos/Sources/Contigua/MenuBarPanel.swift`, `PhonePanel.swift`, `PanelCap.swift`, `PanelProbe.swift`, `MenuBar.swift` | `android/…/server/PanelHold.kt`, `PanelPower.kt`, `AndroidPower.kt` | K2 `PhonePanelTests`, `PhonePanelP3Tests`, `MenuBarPanelMachineTests`, `PanelCapTests`; K1 `PanelHoldTest`; e2e `panel-edge`, `dnd-edge` |
| Phone app | [phone-app.md](specs/phone-app.md) `PHONE` | `macos/Sources/Contigua/ConnectionController.swift` (the peer) | `android/…/app/MainActivity.kt`, `HomeScreen.kt`, `OnboardingScreen.kt`, `DeckApp.kt`, `DeckForegroundService.kt`, `DeckStartup.kt`, `ShizukuClient.kt`, `ShellBinding.kt`, `Prefs.kt` | K1 `DeckStartupTest`, `DeckForegroundServiceTest`, `ShellBindingTest`; e2e `pair`, `mirror` |
| Phone Mirror | [phone-mirror.md](specs/phone-mirror.md) `MIRROR` | `macos/Sources/Contigua/PhoneWindow.swift`, `StreamWindow.swift`, `StreamChrome.swift` | `android/…/server/MirrorFrame.kt`, `MirrorFit.kt`, `WindowStream.kt`, `WindowDevice.kt` | K2 `PhoneWindowSingleTests`, `PhoneScreenOverlayTests`; K1 `MirrorFrameTest`, `MirrorFitTest`; e2e `mirror` |
| Settings | [settings.md](specs/settings.md) `SET-WIN` / `SET-DEV` | `macos/Sources/Contigua/SettingsViews.swift`, `SettingsSidebar.swift`, `SettingsPlacement.swift`, `PhoneSettingsPage.swift`, `DevicesTab.swift` | `android/…/app/Prefs.kt` (the stores the phone reads) | K2 `SettingsSidebarTests`, `SettingsPlacementTests`, `LayoutTests`; e2e `settings`, `nickname` |
| Share & clipboard | [share-clipboard.md](specs/share-clipboard.md) `SHARE` | `macos/Sources/Contigua/ClipboardSync.swift`, `LinkShare.swift`, `Link.swift`, `OpenLink.swift`, `ShareIn.swift`, `FileDrop.swift`, `DropDownload.swift`, `DropSources.swift` | `android/…/server/ClipSync.kt`, `ClipReader.kt`, `ShellClipboard.kt`, `ShareSender.kt`, `DropReceiver.kt`; `android/…/app/ShareActivity.kt`, `ShareIntent.kt` | K2 `ClipboardSyncTests`, `ShareInTests`, `FileDropTests`, `DropDownloadTests`; K1 `ClipGateTest`, `ShareSenderTest`, `DropPolicyTest`; e2e `clip`, `sharein`, `links`, `share`, `drop`, `paste` |
| Spotlight & intents | [spotlight.md](specs/spotlight.md) `SPOT` | `macos/Sources/Contigua/Spotlight.swift`, `Intents.swift`, `IntentsCore.swift`, `IntentsBridge.swift` | `android/…/server/ShellPackages.kt` | K2 `SpotlightTests`, `IntentsCoreTests`; e2e `spotlight`, `intents`, `shortcuts` |
| Transport | [transport.md](specs/transport.md) `PATH` / `DIRECT` | `macos/Sources/Contigua/Session.swift`, `Link.swift`, `PathLayer.swift`, `PathsCore.swift`, `PathsMachines.swift`, `PathStart.swift`, `Discovery.swift`, `DirectConnect.swift`, `Protocol.swift` | `android/…/server/Server.kt`, `Session.kt`, `PathHub.kt`, `PathSession.kt`, `PathRanking.kt`, `LinkPolicy.kt`, `NsdAdvertiser.kt`, `ConnectionGate.kt` | K2 `SessionLifecycleTests`, `HandshakeMachineTests`, `PathSessionTests`, `PathSwitchTests`; K1 `SessionTest`, `PathHubTest`, `PathSwitchTest`; e2e `tls`, `pathstart`, `pathkill`, `pathswitch`, `pathrejoin`, `direct` |

`android/…` is `android/app/src/main/java/app/contigua/`. Each K1/K2 name is a test class in
`android/app/src/test/` or `macos/Tests/ContiguaTests/`; an `e2e` name is a check in
`macos/scripts/check-e2e.sh` (`macos/scripts/e2e-checks.sh` is the list).

## Where the contract lives

- The wire: [PROTOCOL.md](PROTOCOL.md). The moving parts: [ARCHITECTURE.md](ARCHITECTURE.md).
- Product copy and flows: [UX.md](UX.md); tokens and APIs: [DESIGN.md](DESIGN.md).
- Limits: [NFR.md](NFR.md). Security promises: [THREAT-MODEL.md](THREAT-MODEL.md).
- Tests, tiers and "done": [CONTRIBUTING.md](CONTRIBUTING.md). History: [ROADMAP.md](ROADMAP.md).
- A design page in [design/](design/) is a proposal, an audit or a shipped design; only the
  live `> **Status:**` banner says which, and the surface spec always wins.

## Glossary

- **Deck** — the Mac's one home window: search, Open on this Mac, Pinned, All Apps, and the
  A–Z rail. It lists and launches phone apps; it is not a phone screen.
- **Phone Mirror** — the window that shows the phone's own display 0, with Back, Home and
  Recents. An app window is a different surface (one app, its own virtual display).
- **App window** — one Mac window per app running on the phone, streamed from its own
  virtual display; every style, resize and input rule is `WIN`'s.
- **Virtual display** — the Android display the phone creates for one window; its size is
  the Mac's stream size, and it is what lets an app run away from the phone's own screen.
- **Shell server / Shizuku** — the phone-side server runs at shell UID through Shizuku, which
  is what lets it capture, inject and read system state without rooting the phone.
- **Path / Session** — a path is one transport connection (TLS/TCP, or a direct link); a
  session is the logical Mac–phone conversation that outlives and switches paths.
- **Profile** — a separate set of stores (identity, pins, defaults) under one name; `--profile`
  switches it, which is how tests and reviewers stay out of the person's data.
- **K1 / K2** — test tiers: K1 is Android unit tests, K2 is Mac unit tests (`swift test`).
  Higher tiers are e2e, the VM, the emulator and the real devices.
- **Live Text** — VisionKit on a frozen frame of a stream window; it selects and copies text
  and images without letting a click reach the phone.
- **Fake phone** — `tools/fakephone/fakephone.py`, the scripted peer the Mac e2e checks run
  against; it has no real encoder and skips the shell server.
