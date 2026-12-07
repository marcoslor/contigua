# Map: surfaces, files and checks

One row per living surface spec. `docs/specs/<surface>.md` is the requirement table; the
prefix is the ID space its checks name (`DECK-12`, `WIN-5`). Files are the main owners, not
every file; checks are the cheapest proof, run per [CONTRIBUTING.md](CONTRIBUTING.md). Mac
files are under `macos/Sources/Contigua/` (the app) or `macos/Sources/ContiguaCore/` (the
pure core); Android files under `android/core/src/main/java/app/contigua/` (pure
Kotlin/JVM) or `android/app/src/main/java/app/contigua/` (the platform's side).

| Surface | Spec & Prefix | Mac files | Android files | Checks |
|---|---|---|---|---|
| App windows | [app-windows.md](specs/app-windows.md) `WIN` | `AppWindow.swift`, `StreamWindow.swift`, `StreamWindow+ContinueOnPhone.swift`, `AppWindows.swift`, `WindowManager.swift`, `StreamChrome.swift`, `OpeningCover.swift`, `KeepOnTop.swift`, `ContinueOnPhone.swift` (core), `InputComposition.swift`, `VideoLayerView+TextInput.swift`, `PageFront.swift` | `server/WindowStream.kt`, `server/WindowDevice.kt`, `server/WindowCap.kt`, `server/AndroidWindowObserver.kt`, `server/AndroidTaskMove.kt`, `server/TaskRelease.kt`, `server/AndroidPageProbe.kt`, `server/BrowserClassifier.kt` | K2 `WindowChromeTests`, `WindowStyleTests`, `OpeningCoverTests`, `CachedAppLabelTests`, `KeepOnTopMachineTests`, `KeepOnTopTests`, `ContinueOnPhoneMachineTests`, `ContinueOnPhoneTests`, `InputCompositionTests`, `InputCompositionViewTests`, `PageFrontMachineTests`, `BrowserPageActionTests`; K1 `ResizePlanTest`, `WindowCapTest`, `TaskReleaseTest`, `TaskReleaseSessionTest`; e2e `chrome`, `resize`, `multiwin` |
| Phone controls | [controls.md](specs/controls.md) `CTRL` | `ControlsCore.swift`, `ControlsHost.swift`, `ControlIntent.swift` | `server/AndroidZen.kt`, `server/AndroidRinger.kt`, `server/AndroidVolume.kt`, `server/AndroidPower.kt`, `server/PanelHold.kt` | K2 `ControlsCoreTests`, `ControlsRealPathTests`; K1 `ZenControlTest`, `RingerControlTest`, `VolumeControlTest`; e2e `controls`, `focus`, `panel-edge` |
| Deck | [deck.md](specs/deck.md) `DECK` | `DeckViews.swift`, `DeckStart.swift`, `DeckGridScroll.swift`, `DeckSearch.swift`, `DeckRailInput.swift`, `RailLayout.swift`, `DeckWide.swift`, `DeckPlacement.swift`, `BannerAnnouncer.swift` | `server/AndroidLauncher.kt`, `server/ShellPackages.kt`, `server/AppsPush.kt`, `server/AndroidPackageEvents.kt`; `app/DeckState.kt` | K2 `DeckGridTests`, `DeckSearchTests`, `RailLayoutTests`, `DeckStartTests`, `DeckAccessibilityTests`; K1 `LauncherOverloadsTest`, `AppsPushTest`, `AppsPushSessionTest`; e2e `deck`, `deckstart`, `deckrail`, `zoom`; emulator `apps-push` |
| Dock & shortcuts | [dock.md](specs/dock.md) `DOCK` | `DockApps.swift`, `DockMenu.swift`, `DockMessages.swift`, `PhoneAppIcon.swift`, `IconCache.swift` | `server/AppApk.kt`, `server/ShellPackages.kt` | K2 `DockAppsTests`, `DockMenuTests`, `DockShimAckTests`; K1 `IconSizesTest`; e2e `dock` |
| Phone files | [files.md](specs/files.md) `FILES` | `FilesBridge.swift`, `FilesCore.swift`, `FilesDomain.swift`, `FilesDomainController.swift`, `FilesReplica.swift`, `FilesChanges.swift`, `FilesViews.swift`, `FilesThumbQueue.swift`, `FilesWatchSet.swift`, `FsClient.swift` | `server/FsReader.kt`, `server/FsWriter.kt`, `server/FsView.kt`, `server/FsWatcher.kt`, `server/FsMutations.kt`, `server/FsThumbnailer.kt` | K2 `FilesCoreTests`, `FilesReplicaTests`, `FsClientTests`, `ThumbSchedulerTests`; K1 `FsViewTest`, `FsReaderTest`, `FsWriterTest`; e2e `files`, `files-bridge`, `files-write`, `files-watch`, `files-domain`, `files-thumbs` |
| Live updates | [live.md](specs/live.md) `LIVE` | `NotifyCenter.swift`, `PhonePanel.swift` | `app/NotifyEvents.kt`, `app/NotifyLiveThrottle.kt`, `app/NotifyImage.kt` | K2 `NotifyLiveMacTests`; K1 `NotifyLiveTest`; e2e `notify`, `notify-vm`, `notify-actions` |
| Automation (MCP) | [mcp.md](specs/mcp.md) `MCP` | `MCPServer.swift`, `MCPCore.swift`, `MCPToolHost.swift`, `MCPActMachine.swift`, `MCPWindowLedger.swift`, `MCPTools+Windows.swift`, `MCPTools+Screen.swift`, `MCPScreenshotOCR.swift`, `FrameGrab.swift` | `server/UiTree.kt`, `server/UiAutomationTree.kt`, `server/AndroidInjector.kt`, `server/TextEntry.kt`, `server/UiPress.kt`, `server/UiScroll.kt`, `server/UiGuard.kt`, `server/SecureDump.kt` (MCP-120's window list) | K2 `MCPServerTests`, `MCPCancelTests`, `MCPToolHostTests`, `MCPCoreTests`, `MCPToolErrorTests`, `ScreenshotSourceTests`, `MCPScreenshotOCRTests`; K1 `UiTreeTest`, `UiScrollTest`, `UiAutomationTreeTest`, `AndroidInjectorTest`, `LinkNavigateSessionTest`, `UiGuardTest`, `SecureDumpTest`; e2e `mcp`; emulator `tools/emulator/secure-tree.sh` |
| Media | [media.md](specs/media.md) `MEDIA` | `NowPlaying.swift`, `AudioEngine.swift`, `AudioJitter.swift`, `AudioOutputMachine.swift` | `server/MediaScan.kt`, `server/AudioCapture.kt`, `server/AudioFollow.kt`; `app/MediaControl.kt` | K2 `AudioEngineTests`, `AudioJitterTests`, `AudioOutputMachineTests`; K1 `MediaDefaultsTest`, `AudioFollowTest`, `MediaControlTest`; e2e `media`, `audio`, `audiogap` |
| Menus | [menus.md](specs/menus.md) `MENU` | `MenuModel.swift`, `MenuMarks.swift`, `MenuCleanup.swift`, `MenuTrack.swift`, `MenuDump.swift`, `MenuBar.swift`, `RecentPages.swift` (core) | — (the Mac owns the menus) | K2 `RecentPagesTests`, `MenuModelTests`, `MenuMarksTests`, `MenuCleanupTests`, `KeepOnTopTests`, `ContinueOnPhoneTests`, `RecentPagesMenuTests`; e2e `menus` |
| Notifications | [notifications.md](specs/notifications.md) `NOTIFY` | `NotifyCenter.swift`, `NotifyCode.swift`, `NotifyLink.swift`, `NotifyClick.swift`, `NotifyAttachmentComposer.swift` | `app/PdNotificationListener.kt`, `app/PdNotificationBridge.kt`, `app/NotifyEvents.kt`; `server/NotifyGate.kt`, `server/NotifyOpen.kt` | K2 `NotifyMacTests`, `NotifyComposerTests`, `NotifyCodeTests`, `NotifyLinkTests`; K1 `NotifyGateTest`, `NotifySessionTest`; e2e `notify`, `notify-actions`, `notify-media` |
| Pairing | [pairing.md](specs/pairing.md) `PAIR` | `PairingSheets.swift`, `PairingCodeV2.swift`, `IdentityV2.swift`, `TlsV2.swift`, `Profile.swift` | `app/PairingCode.kt`; `e2ee/PairingCodeV2.kt`, `e2ee/PhoneIdentity.kt`, `e2ee/TlsExporter.kt` | K2 `PairingFlowTests`, `PairingCodeV2Tests`, `TlsV2Tests`; K1 `PairingCodeTest`, `PairingCodeV2Test`; e2e `pair`, `gates`, `pairflow`, `tls` |
| Phone controls in the panel | [panel.md](specs/panel.md) `PANEL` | `MenuBarPanel.swift`, `PhonePanel.swift`, `PanelCap.swift`, `PanelProbe.swift`, `MenuBar.swift`, `PageFront.swift` | `server/PanelHold.kt`, `server/PanelPower.kt`, `server/AndroidPower.kt`, `server/PageGate.kt`, `server/AndroidPageProbe.kt` | K2 `PhonePanelTests`, `PhonePanelP3Tests`, `MenuBarPanelMachineTests`, `PanelCapTests`, `PanelPageMachineTests`, `PanelBrowserPageTests`; K1 `PanelHoldTest`, `PageFrontTest`; e2e `panel-edge`, `dnd-edge` |
| Phone app | [phone-app.md](specs/phone-app.md) `PHONE` | `ConnectionController.swift` (the peer) | `app/MainActivity.kt`, `ui/HomeScreen.kt`, `ui/OnboardingScreen.kt`, `ui/DeckApp.kt`, `app/DeckForegroundService.kt`, `app/DeckStartup.kt`, `app/ShizukuClient.kt`, `app/BinderStart.kt`, `app/ShellBinding.kt`, `app/Prefs.kt`, `app/ConnectionsMachine.kt`, `app/ConnectionsControl.kt`, `app/ConnectionsTileService.kt`, `app/ShareShortcuts.kt`, `app/SendPageTileService.kt`, `app/PageReadingSync.kt` | K1 `DeckStartupTest`, `DeckForegroundServiceTest`, `ShellBindingTest`, `BinderStartTest`, `ConnectionsMachineTest`, `ConnectionsControlTest`, `ShareShortcutsTest`, `SendPageTileTest`; e2e `pair`, `mirror`; emulator `shizuku-background` |
| Phone Mirror | [phone-mirror.md](specs/phone-mirror.md) `MIRROR` | `PhoneWindow.swift`, `StreamWindow.swift`, `StreamChrome.swift` | `server/MirrorFrame.kt`, `server/MirrorFit.kt`, `server/WindowStream.kt`, `server/WindowDevice.kt` | K2 `PhoneWindowSingleTests`, `PhoneScreenOverlayTests`; K1 `MirrorFrameTest`, `MirrorFitTest`; e2e `mirror` |
| Settings | [settings.md](specs/settings.md) `SET-WIN` / `SET-DEV` | `SettingsViews.swift`, `SettingsSidebar.swift`, `SettingsPlacement.swift`, `PhoneSettingsPage.swift`, `DevicesTab.swift` | `app/Prefs.kt` (the stores the phone reads) | K2 `SettingsSidebarTests`, `SettingsPlacementTests`, `LayoutTests`; e2e `settings`, `nickname` |
| Share & clipboard | [share-clipboard.md](specs/share-clipboard.md) `SHARE` | `ClipboardSync.swift`, `ClipPull.swift` (core), `LinkShare.swift`, `Link.swift`, `OpenLink.swift` (the Services entries), `ShareIn.swift`, `FileDrop.swift`, `DropDownload.swift`, `DropSources.swift`, `HandoffWindow.swift`, `PageFront.swift` | `server/ClipSync.kt`, `server/ClipReader.kt`, `server/ClipPull.kt`, `server/ShellClipboard.kt`, `server/ShareSender.kt`, `server/DropReceiver.kt`, `server/PageUrl.kt`, `server/PageFrontGuard.kt`, `server/PageGate.kt`, `server/PageShare.kt`, `server/AndroidPageProbe.kt`; `app/ShareActivity.kt`, `app/ShareIntent.kt`, `app/ShareShortcutPolicy.kt`, `app/ShareShortcuts.kt`, `res/xml/shortcuts.xml`, `app/SendPage.kt`, `app/SendPageTileService.kt`, `app/PageReadingSync.kt` | K2 `ClipboardSyncTests`, `ClipPullMachineTests`, `PasteFromPhoneTests`, `ShareInTests`, `FileDropTests`, `DropDownloadTests`, `HandoffFlowTests`, `HandoffNoticeTests`, `SendToPhoneServiceTests`, `PageFrontMachineTests`, `PanelPageMachineTests`; K1 `ClipGateTest`, `ClipPullTest`, `ClipPullSessionTest`, `ShareSenderTest`, `DropPolicyTest`, `ShareIntentTest`, `ShareShortcutTest`, `ShareShortcutsTest`, `PageUrlTest`, `PageFrontTest`, `SendPageTileTest`; e2e `clip`, `sharein`, `links`, `share`, `drop`, `paste` |
| Spotlight & intents | [spotlight.md](specs/spotlight.md) `SPOT` | `Spotlight.swift`, `Intents.swift`, `IntentsCore.swift`, `IntentsBridge.swift` | `server/ShellPackages.kt` | K2 `SpotlightTests`, `IntentsCoreTests`; e2e `spotlight`, `intents`, `shortcuts` |
| Transport | [transport.md](specs/transport.md) `PATH` / `DIRECT` | `Session.swift`, `Link.swift`, `PathLayer.swift`, `PathsCore.swift`, `PathsMachines.swift`, `PathStart.swift`, `Discovery.swift`, `DirectConnect.swift`, `Protocol.swift` | `server/Server.kt`, `server/Session.kt`, `server/PathHub.kt`, `server/PathSession.kt`, `server/PathRanking.kt`, `server/LinkPolicy.kt`, `app/NsdAdvertiser.kt`, `server/ConnectionGate.kt` | K2 `SessionLifecycleTests`, `HandshakeMachineTests`, `PathSessionTests`, `PathSwitchTests`; K1 `SessionTest`, `PathHubTest`, `PathSwitchTest`; e2e `tls`, `pathstart`, `pathkill`, `pathswitch`, `pathrejoin`, `direct` |

Each K1/K2 name is a test class in `android/core/src/test/`, `android/app/src/test/`,
`macos/Tests/ContiguaCoreTests/` or `macos/Tests/ContiguaTests/`; an `e2e` name is a check in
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
