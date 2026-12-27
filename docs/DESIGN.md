# Contigua — Design system (v0)

Companion to [UX.md](UX.md) (flows and copy). This file is prescriptive: use these exact
APIs and values. If something is not specified here, use the platform default and do
not invent styling. No hard-coded colors except where a hex is given below.

The accepted next look for both apps, not built yet, is [design/one-look.md](design/one-look.md).

## 1. macOS (macOS 26, SwiftUI first)

### Tokens
| Token | Value |
|---|---|
| Spacing | 4 · 8 · 12 · 16 · 24 · 32 (use only these) |
| Radii | panel/window content 26 · card 20 · row 14 · cell 14 · app icon 13 (`.continuous`) · digit box 12 · chips/bars `Capsule()` |
| Type | Welcome title `.largeTitle.bold()` · tagline `.title3` + `.secondary` · section headers `.headline` · rows `.body` / subtitle `.subheadline` + `.secondary` · helper/error `.callout` · chips/labels `.caption` · all numbers `.monospacedDigit()` |
| Color | `Color.accentColor`, `.primary/.secondary/.tertiary`, `.quaternary` fills, system `.green/.orange/.red` for status only. Vibrancy comes from glass; never set text color on glass beyond hierarchical styles |

### Liquid Glass rules
- Glass is for the **floating/navigation layer** only: cards, rows in lists over a backdrop, the launcher panel, chips, the Immersive pill, footer buttons. Never put glass on glass: content *inside* a glass surface uses `.quaternary` fills or accent tints, not another `.glassEffect`.
- Static surfaces: `.glassEffect(.regular, in: .rect(cornerRadius: R))`. Things the user clicks/hovers that are themselves glass (rows, chips): `.glassEffect(.regular.interactive(), in: …)`.
- Group adjacent glass elements in `GlassEffectContainer(spacing: 8)`; give morphing elements `.glassEffectID(id, in: ns)` with a `@Namespace var ns`.
- Buttons: the one primary action per screen = `.buttonStyle(.glassProminent)` (accent-tinted); everything else = `.buttonStyle(.glass)`. Destructive = `.glass` + `role: .destructive`. Primary uses `.controlSize(.large)`, row buttons `.controlSize(.small)`.
- AppKit-hosted bits (launcher `NSPanel`, the Immersive pill): `NSGlassEffectView` with `cornerRadius` set, SwiftUI content as its `contentView` via `NSHostingView`. Inside a stream window the content is AppKit instead (`GlassPillView` in `GlassHosting.swift`: an `NSStackView` of spinner, caption label and link button), so the window path links no SwiftUI (docs/design/window-host.md). Multiple adjacent ones go in `NSGlassEffectContainerView`.
- Reduce Transparency / Increase Contrast: rely on system fallback; do not add custom fallbacks.

### Motion
- Default: `.smooth(duration: 0.3)`. Appear/expand: `.spring(response: 0.32, dampingFraction: 0.86)`. Dismiss: `.easeIn(duration: 0.15)`.
- List rows insert/remove: `.transition(.opacity.combined(with: .move(edge: .top)))`.
- Status text changes: `.contentTransition(.numericText())` for numbers, `.contentTransition(.opacity)` for labels.
- Reduce Motion (`Motion.reduce`/`Motion.duration` in `macos/Sources/ContiguaWindowHost/MotionReduce.swift`, Foundation only so the stream windows link no SwiftUI; `Motion.animation` in `Motion.swift`): every transition, scroll and menu-bar card fade draws its end state at once, moves become opacity-only, and the card's 0.12 s open/close is 0 s (panel.md PANEL-4). A Deck banner that appears is also spoken once, with its detail, throttled to one announcement per distinct text in 2 s (`BannerAnnouncer`).
- Pulses: the status item's two-frame `apps.iphone` pulse **stays** while reconnecting, because it is the icon's only way to say so (panel.md PANEL-1/PANEL-25). The Deck chip's reconnect `symbolEffect(.pulse)` and the pairing sheets' success `bounce` are decoration and stop under Reduce Motion; the orange dot and the green checkmark still appear.

### Deck (one window; Welcome, Nearby and Phone are its states)
Spec of every state, copy and transitions: [design/mac-redesign.md](design/mac-redesign.md) §3. Values:
- `Window("Contigua", id: "deck")`, default 760×600, min 640×420 (below that the toolbar's pill and Phone button fall into the overflow menu; below 592 the A–Z rail hides rather than shrink its 20 pt targets), `.windowResizability(.contentMinSize)`; the standard titled
  window with the macOS 26 glass toolbar. No custom window backgrounds except Welcome.
- **Welcome:** plain system window background (no gradient), toolbar hidden; centered card 440 wide, padding 32,
  `.glassEffect(.regular, in: .rect(cornerRadius: 28))`, VStack spacing 24: app icon 96 · title · tagline · three step rows
  (`iphone.and.arrow.forward`, `bolt.badge.checkmark` + "How?" `Link`, `wifi`; symbols `.hierarchical`, `.tint`) · **Find my phone**
  `.glassProminent .controlSize(.large)`, full width.
- **Nearby rows** in `GlassEffectContainer(spacing: 8)`: HStack(spacing 12) `iphone.gen3` 22 pt `.secondary` · name `.body` + model
  `.subheadline .secondary` · Spacer · **Pair** `.glassProminent .controlSize(.small)` (remembered phones: "Paired" `.secondary`;
  rejected: "Pair again" `.orange` + button). Row padding 12, ≥ 52 pt, `.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))`.
  No footer: discovery and the code are the one way to pair (#384). Empty state: `ProgressView().controlSize(.small)` +
  "Looking for phones on this network…" `.body .secondary` + "Make sure Contigua is open on your phone." `.callout .tertiary`, shown after 0.4 s
  (after a long search: "Still nothing? Check that your phone is on the same Wi-Fi.").
- **Phone mode toolbar:** `navigationTitle` = the phone's user-visible name (Settings > About phone; the model only when the phone has none — it arrives as `welcome.device.name`);
  `ToolbarItem(.status)` pill, `.caption`, 10 pt horizontal padding, ≥ 28 pt high: 7 pt `circle.fill` (green connected, secondary connecting/offline, orange reconnecting with
  `.symbolEffect(.pulse)` or pair again). **Connected shows the dot alone** (the title names the phone); every other state adds its text. When connected: `lock.fill` `.secondary` only
  while the phone is locked (unlocked shows nothing), then the battery glyph for the level — `battery.0/25/50/75/100percent` by nearest quarter, `battery.100percent.bolt` while
  charging — and the `%` `.monospacedDigit()`, `.secondary`, `.red` below 13 % when not charging. Tooltip: "Connected, phone locked, battery 24 %".
  The pill is a button: it opens the phone controls (the menu bar panel's shared `PhonePanelView`) in a `.popover`, so the same
  P3 tiles (Do Not Disturb, Ringer, Ring/Stop Ringing, Turn Off Screen), the volume slider, the Now Playing picker and the window actions are one click away in the Deck.
  `ToolbarItem(.primaryAction)` **Phone** (`iphone.gen3`); `.searchable(placement: .toolbar, prompt: "Search apps")`.
- **Header groups** (at every width): one group packed at the left — traffic lights, then the connection
  chip (`ToolbarItem(.navigation)`; `.status` would float it in the middle of the toolbar on macOS), then the
  `navigationTitle`; one group packed at the right — **Phone**, the Settings gear (`gearshape`, SettingsLink,
  "Settings", ⌘,), then the search field (`DefaultToolbarItem(kind: .search, placement: .primaryAction)`;
  macOS pins a `.toolbar` search field at the trailing end of a window toolbar, so it renders last whatever
  order the toolbar content declares). Nothing floats in the middle: the system's own leading/trailing
  placements pin the groups to the edges.
- **Banner:** `Label(text, systemImage: "exclamationmark.circle.fill")` `.callout`, padding 12, `.glassEffect(.regular, in: .rect(cornerRadius: 14))`, at most
  one trailing `.glass .controlSize(.small)` button (`.glassProminent` for **Pair again**), below the toolbar; one banner at a time.
- **Grid (D):** `DeckGridLayout` places cells from the width of the pass that draws them. At 100 %: 96×108 cells,
  64×64 icons `.clipShape(.rect(cornerRadius: 13, style: .continuous))` inside a 16 pt hover corner, 8 pt icon-label
  gap, fixed 16 pt column gap and row spacing, 24 pt vertical inset; the block is centred, capped at 880 pt and
  reserves the rail's 44 pt on its trailing side (5 columns at 640, 6 at 760, 8 at 1000+). A cell and its icon keep
  one size at every window width: a resize only changes the column count, and past the 880 pt cap the block keeps its
  eight columns and grows its margins instead of scaling a tile. The default icon size is 125 %, so a fresh Deck
  draws 120×135 cells, 80 pt icons and 20 pt gaps, and the same widths carry 4, 5 and 6 columns. A title-bar double-click or the green button takes
  the system's standard frame (the screen's visible frame); a second zoom returns the frame it came from.
  Label `.caption` 1 line `.truncationMode(.middle)`; a name the line truncates carries the full name in its help tag.
  Hover `.fill(.quaternary)`;
  selected `.fill(Color.accentColor.opacity(0.22))`. ⌘+/⌘−/⌘0 scale cell, icon, gaps, inset and cap together
  (0.75/1/1.25/1.5, `deckZoom`) on the Deck only; ⌘0 returns to the 125 % default. Loading: one "Loading apps…" `.callout .secondary` line above 12 silent `.redacted(reason: .placeholder)`
  cells (a cell never says Loading). **Icons** come
  from the phone, cached per phone (device id + package). While one is on its way: a 64 pt `.quaternary` rounded square.
  When the phone has none (or the link is down): a generated tile — rounded square (13, continuous) with a top→bottom
  gradient of a hue derived from the package name (FNV-1a, so it is stable), the app's initial in
  `.system(size: 26, weight: .semibold, design: .rounded)` white. Never pixel art.
  Offline/reconnecting: `.opacity(0.5)`, not clickable. No matches: "No apps match “query”" `.callout .secondary`,
  height 120; a phone with no launchable apps: "No apps on this phone." in the same place.
- **Start page (D1 two rows, ISS-74):** above the grid, in reading order: **Open on this Mac**, **Pinned**, **All Apps**.
  Every section is laid out in the same column grid as All Apps — one `DeckPageLayout` computes the block once, and a
  section is a range of cells in it, so a Pinned tile in column 3 sits exactly above the All Apps tile in column 3.
  Section headers are `.system(size: 11, weight: .semibold)` `.secondary`, at the grid's leading edge (never the
  window's): 10 pt above the first header, 6 pt from a header to its row, 10 pt between sections; the grid keeps its
  own 24 pt inset when no section is above it, so a page with nothing pinned and no window is the plain grid. A
  section starts a new row; no row holds more tiles than the grid has columns (Open and Pinned wrap). An empty
  section is not drawn (no header, no gap). A tile in Open carries a 14 pt accent circle with a 7 pt white
  `macwindow` at the icon's bottom-trailing corner; the row's order is the windows' front-to-back order. The pins are
  at most eight, in pin order, from the tile's context menu (**Pin** / **Unpin**; the ninth is disabled with the help
  tag "You can pin up to eight apps."). While the search field has text the sections collapse to the results.
  With 2+ phones the title is a menu of the remembered phones (the one in use checked; **Phone Settings…** opens
  Settings) and the window's own title is empty; with one phone it is the phone's name as before.
- **Agents (DECK-36):** while an agent owns a window or a hand-over waits, above the start page and outside its scroll: the section
  header ("Agents", the sections' 11 pt semibold `.secondary`, 6 pt to the rows) at the 16 pt inset the banner uses,
  10 pt under the toolbar or banner, then the rows in `GlassEffectContainer(spacing: 8)`: HStack(spacing 12) the
  app's icon 22 pt (5 pt continuous corners; `sparkles` `.secondary` with none) · the name `.body` (one line, middle
  truncation) over where it is (`.subheadline .secondary`: "On screen", or "Hidden" for a window an agent opened with
  `hidden: true`, MCP-127, or "Waiting for you" while a hand-over waits, MCP-126) · Spacer · **Show**, **Keep**,
  **Close** (**Show**, **Done**, **Close** while waiting; Done's help tag is the strip's), each
  `.glass .controlSize(.small)` with a help tag. Row padding 12 × 8, ≥ 44 pt,
  `.glassEffect(.regular, in: .rect(cornerRadius: 14))`. No accent, badge or animation of its own; it appears and goes
  with the Deck's row transition. VoiceOver reads a row as one element ("Chrome, On screen", hint "Opened by an AI
  agent") whose actions are the row's three buttons. Never dimmed with the page.
- **A–Z rail (D):** a 26 pt column beside the grid's last column, 18 pt to its right (the grid block and the rail are
  centred together, so the margin past the rail grows with a wider window); A–Z + `#` at 9 pt in an 11 pt rest box on a
  rest pitch of at most 20 pt, giving way down to 18 pt (and then to every other or every third letter) before the rail
  hides — each letter is a 20 pt target at rest, and a short window never shrinks it; current letter accent, empty
  letters dimmed. Shows when the search field is empty and there are ≥ 30 apps; a click/drag scrolls to that letter's
  first app, and an empty letter skips forward. The current letter follows the first app in the top visible row.
  While the mouse button is down on the rail (a press, or a drag across letters) the letter a jump would land on
  lights its All Apps tiles: each at 1.08× (a transform, so nothing reflows) with a semibold label, and every other
  All Apps tile at 30 % opacity. Hover alone lights nothing on the grid. The Open on this Mac and Pinned sections —
  tiles and headers — never dim or lift; section headers never dim. It fades in over 0.12 s ease-out and cross-fades
  between letters. A release after a click (under the 300 ms click threshold) keeps the emphasis for the 1000 ms
  linger, then returns to rest over 0.2 s; a press held 300 ms or longer, or a drag to another letter, ends it at
  once over 0.2 s; a wheel or trackpad scroll, a search, a zoom change or going offline ends it at once. Reduce Motion
  draws no scale and no animation and applies the fade at once; the linger still applies. The rail takes the pointer
  only in the letters' column widened by 4 pt each side (the gaps and 4 pt above and below the letters belong to the
  nearest letter); the strip to its right is the grid's, so the wheel scrolls there.

- **App icons:** every tile is the shared `PhoneAppIcon` render (docs/design/dock.md §Icons) at 224 px — the macOS
  squircle (22.5 % corners), the adaptive `fg`/`bg` layers at full opacity cropped to the visible 72 dp of the 108 dp
  canvas, or the flat icon drawn by its own shape (covering the tile, or at 78 % on a plate tinted from its edge),
  with one small top light and a specular edge. Nothing is tinted or put under a material, so the tile
  shows the phone's colours; hovering lifts the tile by 4 %. The tile draws the render or the placeholder, never the
  bare flat image. The Dock, Launchpad and Spotlight use the same renderer, so an app's icon is the same everywhere;
  placeholders and the generated tile are unchanged, and `mono` is stored for a later round.

### Pairing-code sheet (numeric comparison)
- `.sheet`, frame width 400, padding 32, VStack spacing 24: title "Pair with *phone name*" `.title3.weight(.semibold)` · the code · one line `.callout`
  (state text, see docs/UX.md) · **Cancel** `.glass` (Esc), or **Try again** `.glassProminent` after denial/timeout.
- Code: "482 913" (3+3, one space), `.system(size: 52, weight: .semibold, design: .monospaced)`, `.kerning(4)`, `.primary`, height 60. Nothing is typed: no field, no boxes, no submit.
- Line while comparing: "Tap Allow on your phone if it shows the same code." Before the code arrives: spinner + "Contacting *phone name*…".
- Success: `checkmark.circle.fill` 64 pt `.green` `.symbolEffect(.bounce)`, sheet closes after 0.6 s.

### App windows
- `NSWindow` styleMask `[.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]`, `titlebarAppearsTransparent = true`, `titleVisibility = .hidden` (the title = app
  name still names the window in the Window menu and Mission Control). There is no `NSToolbar`: the chrome is ours — a 28 pt stream bar/pill (Framed's bar is 38 pt, Compact uses AppKit's title bar) — and the traffic lights sit at the style's inset where our chrome places them (7 pt in the Immersive pill, 12 pt in Framed's bar; BarGeometry); Compact and full screen leave them to AppKit. New windows cascade 28 pt from the top-left of the main screen (never centred over the Deck) and
  restore their saved frame per app from the `streamFrames` store (`WindowManager`), not `setFrameAutosaveName`.
- **The content fills the window.** The window's content view (`StreamChromeView`, plain AppKit) fills it under a clear, hidden titlebar, and the style paints the bar or frame over the stream. The video view fills the style's stream rect, so the window's frame is the stream plus the style's chrome. The virtual display is that stream area × backing scale, exactly:
  rounded down to the phone's encoder alignment (2 px on the person's phone) inside its reported limits, and the phone fits nothing coarser (ISS-39; a phone that sends no
  `device.encoder` keeps the old multiple of 16 clamped to 320–2560). Such a frame is the view's own pixels and is drawn 1:1 (`Letterbox` `.oneToOne`). A settled frame more than
  1 px off but within 2 % of the view's shape (a coarser encoder step, an older phone, the cap) stretches over the view (`.stretch`, `videoGravity = .resize`) instead of showing
  thin black bars, and input is mapped against the same rectangle. A real mismatch is cropped:
  while the window has asked for a new size and no frame at that size has arrived, the last frame fills the view (`videoGravity = .resizeAspectFill`, a centred crop) so a live drag
  shows no black bars; a config within one alignment step ends it, and 2 s after the last ask with no answer it falls back to aspect-fit. Input is mapped against the same rectangle
  (`Letterbox.placement` and `videoRect`), so a click lands on the pixel under the pointer even mid-resize. The Phone Mirror is the exception: it mirrors the phone's fixed screen,
  so its letterbox is never cropped.
- **Window chrome by style** (`StreamChrome.swift` + `WindowStyle.swift`; View ▸ Window Style, ⌥⌘F toggles). Three styles, all remembered per app package with no stored choice = Framed. **Framed** is the stream inside a frame on all four sides: 38 pt above, 5 pt on the other three (a 900×600 pt stream is a 910×643 pt window), a 0.5 pt black hairline, inside it a 1 pt lighter rim, a 21 pt continuous window radius, a 12 pt picture radius (deliberately not concentric: 21 − 5 is 16), a top highlight fading over the first 10 pt, and the system material (`.underWindowBackground`, which samples the desktop behind the window, not the picture): a 90 % tint toward #2c3137 in dark appearance, a 12 % white veil in light. The measured reference is the system's Quick Look preview window at 2× (dark: #2c3137 over a cool backdrop and #32302f over a warm one; light values from the fixture captures). The picture is one continuous rounded rect with no inner padding; the display's pixels are the picture's, never the frame's. The traffic lights are 14 pt square, 12 pt in from the window's left and top edges; our controls mirror them 12 pt in from the right. **Compact** is the stream under a band as tall as AppKit's title bar (32 pt on macOS 27): the stream's own top edge mirrored and blurred under AppKit's transparent title bar (none of it in full screen). **Immersive** is the old borderless pill style: the window is exactly the stream, the lights and our controls live on a clear-glass pill that a rest at the stream's top-left brings in (72×32 pt hot zone, 350 ms short delay, one 0.15 s fade in and out for the whole pill — glass, capsules, Live Text and lights together — 6 pt inset, 28 pt tall, 8 pt corners), and a click in the zone before the pill shows is the app's own touch.
  - **Compact.** The stream under its band, in AppKit's transparent, full-size title bar; the band's height is AppKit's own title-bar height,
    read from `NSWindow.frameRect(forContentRect:styleMask:)`, never a number of ours. Public API only, in four layers from the bottom: an
    opaque layer in the band's mean colour (the window background until the first read), the system's `NSBackgroundExtensionView` whose
    content view is the stream (windowed Compact only: it spans the window and mirrors the stream's top edge up into the band), the system's
    clear `NSGlassEffectView` over the band (no corner radius, a 14 % tint away from the title's ink, #147), then our title and AppKit's own
    lights and trailing `NSTitlebarAccessoryViewController` with the window kind's actions and Live Text. A mirror that draws nothing leaves
    the opaque layer, never the desktop (#45); the window background is `.windowBackgroundColor`. The title is solid white or black ink by
    the band's mean luminance with a margin (`BarTone`, WIN-69); the accessory takes the ink's appearance. The band is read on shown frames
    only, at most once a second: one Core Image area average of the displayed frame's top rows, off the main thread. The window's own title
    stays set and hidden (Window menu, VoiceOver, Mission Control).
  - **Framed bar.** The material, hairline, rim and highlight are the chrome's; the title is one 13 pt semibold label in the system label colour
    (the material owns the contrast) with the phone suffix, centred in the space between the lights and our controls (not on the window's
    centre: equal gaps either side, in Compact's band too), middle-truncating and keeping 8 pt clear of both. The
    traffic lights are the system's own buttons on the taller bar's line; nothing of Quick Look's own titlebar or buttons is drawn. A press in the 38/5 pt
    margins or outside the picture's rounded corners is the window's — a drag, or a double-click zoom — never a phone touch.
  - **Full screen.** Looks the same in every style (WIN-14): the windowed chrome goes, the stream fills the screen, and the only chrome is the
    window's own native title bar — solid, in the system's appearance, the standard lights and the window's title "<App> (<phone>)", nothing
    else — which the system brings down with the menu bar at the top edge and times itself. None of our views draws there; View ▸ Live Text
    and the Navigate menu reach the bar's controls.
  - **Switching.** View ▸ Window Style's Framed/Compact/Immersive radio items and Toggle Window Style (⌥⌘F, cycling Framed → Compact → Immersive): the window grows or shrinks by the difference in the
    styles' chrome (`WindowStyle.frameInsets`: our insets plus AppKit's title bar where the mask has one) (`WindowStyle.frame` moves it down just enough when the new chrome would poke above the visible frame) and the choice lands per package
    under `chrome.style.<package>` (`chrome.style.phone` for the Phone Mirror; values `mat`, `bar`, `pill`); a window with nothing stored opens Framed, and a stored value the app does
    not know is ignored (no migration of the old names).
  - `DebugInput windowstyle framed|compact|immersive|toggle` drives it; `--debug-chrome-state FILE` writes `style=framed|compact|immersive lights=shown|hidden pill=shown|hidden title_visible=yes|no lights_managed=us|appkit fullscreen=yes|no clicks=N`
    (N = clicks the bar's or the frame's background received) there for the e2e check.
- **Disconnection overlay (stall and link down):** the whole content view — Framed's bar included; Compact's title bar is AppKit's, above it — as one sheet: the last frame under one acrylic
  (`NSVisualEffectView` `.hudWindow` with a black dim, 0.38 in dark and 0.50 in light so white ink keeps 4.5:1), with the window's icon (96 pt, corner 22),
  the title "Not responding" / "Reconnecting…" / "Phone offline" (15 pt semibold) and "Waiting for <phone>…" (12.5 pt) centred in the body. No buttons; the
  traffic lights and the bar's controls ride above it, and every other click is the overlay's (the stream is frozen). It comes with the picture's state: 1.5 s
  of silence, or 1 s after the link drops ("Phone offline" at 15 s); a frame or the reconnect takes it away.

### Trackpad input (stream windows)
The phone is a touch screen, the Mac has a pointer and a trackpad. Everything reaches it as the touches, scroll and key frames of docs/PROTOCOL.md; the aim is that the trackpad feels like
using the phone with fingers.

| On the Mac | The phone sees |
|---|---|
| Click, click-drag | one finger (TOUCH pointer 0) |
| Mouse wheel (line units, or no gesture phase) | SCROLL (`ACTION_SCROLL`, `SOURCE_MOUSE`), one notch per wheel unit |
| Two-finger scroll (phased) | **one finger dragging**: DOWN at the cursor, one MOVE per scroll event, UP when the fingers lift. Android's own slop, drag, overscroll and fling apply; the momentum events are dropped because Android flings by itself |
| Pinch / rotate / two-finger gestures | **two pointers from the raw fingers** (below) |
| Pinch / rotate without raw fingers | the coarse emulation: two pointers symmetric around the cursor, scaled by the magnification, turned by the rotation (`PointerGesture`) |
| Two-finger double tap (smart zoom) | a double tap at the cursor |
| Three or more fingers | nothing: Spaces, Mission Control and the rest stay the system's |

- **Scroll as a drag** (`ScrollDrag`). The finger moves 1:1 with the scroll deltas, in window points (a point is a dp on the phone at the default density), in the direction AppKit reports them (the
  deltas already follow natural scrolling: the content follows the fingers). A drag that travels less than 12 pt ends as CANCEL, not UP, so a resting two-finger touch never becomes a tap. The finger
  stops at the video's edge and comes back the moment the scroll reverses. Events are sent as they arrive, none merged or delayed: the phone stamps each one when it arrives, so the Mac's cadence
  and the lift (UP right after the last MOVE) are the velocity Android computes its fling from.
- **Raw fingers** (`allowedTouchTypes = [.indirect]`, `touchesBegan/Moved/Ended/Cancelled`). NSTouch gives each finger's `normalizedPosition` and the surface's `deviceSize` (points of 1/72 in), so the
  fingers are converted to millimetres. Pointer *i* = cursor + (finger *i* − the fingers' centroid when the second one landed) × 4 pt per mm (`TrackpadPinch`, tunable), clamped to the video. The cursor,
  not the finger position on the pad, says where in the app it happens; a spread of 20 → 60 mm becomes 80 → 240 pt. Resting touches are not reported (`wantsRestingTouches = false`).
- **How the two paths share two fingers** (`TrackpadGestures`; exactly one of them reaches the phone). Two fingers landing starts a classification; the scroll events that arrive meanwhile are held.
  Once the fingers have travelled 2 mm, translation of their centroid against change of their distance or angle (the larger wins) decides: *pan* releases everything held as one MOVE after the DOWN and
  lets the scroll events drive the drag; *pinch* puts down two pointers where the fingers landed, moves them to where they are, and ignores the scroll, magnify and rotate events of that gesture.
  A pinch ends when one finger lifts (both pointers go up) and nothing more happens until all fingers are off. A magnify or rotate event while two fingers are down only settles a pinch the fingers have
  not classified yet. A scroll that ends before the verdict still scrolls if it travelled 12 pt. Without raw touches (`touchesAvailable` false) scroll goes straight to the drag and magnify/rotate use the
  coarse emulation.
- **Cancelled, not released:** a click or right click in the middle of a gesture, the window losing key, a third finger, and a `cancelled` scroll phase all send CANCEL for every pointer, and the rest of that
  gesture is ignored.
- **Show Touches** (View → Show Touches; off by default; one setting for every window, kept in the profile's defaults). While a trackpad gesture holds pointers on the phone, a 34 pt dot per pointer
  (`white` 32 % fill, 1.5 pt `white` 85 % border, soft shadow) is drawn over the video at the position the phone was told, fading out in 0.2 s when the pointer goes up. It shows what Android sees, including
  the one finger of a scroll; mouse clicks are not drawn.
- **Compared with the Xcode Simulator.** The Simulator has a pointer and a trackpad too, and settles it differently: a click is a finger; holding Option shows two mirrored fingers around the centre for
  pinch, and moving them (Shift locks them together) is its two-finger gesture; a trackpad scroll is converted into a drag. Contigua keeps the click-is-a-finger and scroll-is-a-drag parts (but keeps the
  wheel a wheel) and drops the modifier: the trackpad's own pinch, rotate and two-finger gestures are the gestures, because the raw fingers are available, so a pinch needs no mode, follows the real finger
  distance and rotation, pans while it zooms, and is anchored at the cursor like a thumb on the glass. The Option-drag dots are what Show Touches draws, for any gesture. The mirrored-dots mode remains the
  fallback for a Mac without trackpad touches, as the magnify/rotate emulation.

### Settings
- The one Settings window (SET-WIN-07): 720×560 pt, a 240 pt source list and a 480 pt detail, placed and remembered as SET-WIN-09 says. The source list's first group is **Phones** — one row per remembered phone with its name, state and the in-use mark, then **Add Phone…** — and its second is **This Mac** with **General**, **Input** and **Automation**. There are no tabs: choosing a row shows that page in the detail and names the window. `Form` + `.formStyle(.grouped)` in the detail.
- General: **Show phone files in Finder** (only when this build and signature support it), **Launch at login**, **Show in menu bar**, **Share clipboard with your phone** with its off/on sentence, **Show phone apps in the Dock**, **Default window density**, any app overrides, **Reveal controls after**, and last **Not available in this build** (SET-WIN-10): uniform status rows with short trailing status, caption reason, and help tag for any unavailable shipped capability (**Show phone files in Finder** and **Spotlight for phone apps** when CoreSpotlight refuses this launch), with one footer carrying the signature's Local Network sentence and the one signing-guide link.
- Input: **Secondary click (two-finger click)** with the chosen option's explanation, and **Hover over Android apps** with its own line.
- Automation: **Allow AI agents to control your phone** and its one explanation; while on, **Agents connected** with **Disconnect agent**, the one setup line to paste into an AI agent app with **Copy**, and the tool-call logging sentence (SET-WIN-12, MCP-15).
- A phone's page (SET-DEV-06): header (icon, name, state, **Use This Phone** / **Pair Again…**), then the plain sections Phone, Notifications, Browser (the mirrored **Read the page open in the phone's browser** switch, disabled with "Connect this phone to change this setting." while that phone is away), Applications, Screen and Forget, with **Forget This Phone…** alone at the end in red.

- **The bar's geometry (BarGeometry).** 14 pt traffic lights, 7 pt in from
  the left, the top and the bottom, in a 28 pt bar; the 28 pt Live Text button
  mirrors them 7 pt in from the right, centred on the lights' line, with the
  window kind's capsules before it (an app window's Back, the Mirror's four).
  On an app window the "+" capsule rides after Live Text and takes the 7 pt
  right inset, a 6 pt capsule gap after it: Back · Live Text · +
  (`HeaderBar.isTrailing`). While an agent owns or holds the window (WIN-90) the agent
  marker leads the row in a capsule of its own, 6 pt before the kind's first
  capsule: one 32×28 pt button with `sparkles` at the bar's 14 pt medium
  weight and the capsule's own symbol colour, like every bar control (no
  accent, no badge, no animation): Agent · Back · Live Text · +. Its menu is a
  plain `NSMenu` under the marker. While a hand-over waits (MCP-126) the same
  button shows `hand.raised` (help "An AI agent is waiting for you"), and the
  band's **Your turn** strip (`HandOverStripView`) hangs over the picture's
  top, centred, 8 pt in from its sides and its top (under Immersive's pill
  row), at most 520 pt wide: system `NSGlassEffectView`, 12 pt corners, 10 pt
  padding; "Your turn" at the system size, semibold, label colour; under it
  `AI agent: “<reason>”` at the small system size, secondary label colour,
  wrapped to at most 3 lines; a standard push **Done** at the trailing edge,
  vertically centred, with no key equivalent (Return belongs to the phone). It
  sits above every cover, so Done is always reachable. The
  Immersive pill and the covers' top row use these numbers; Compact's title
  bar is AppKit's own, at the system's height. Framed's taller bar is 38 pt with the same 14 pt lights 12 pt in from the
  left and top, and our controls 12 pt in from the right. Under the opening
  cover a Framed window's lights already sit at 12 pt, so the first frame
  moves nothing, and the bar's controls are hidden until that frame in every
  style. Where our chrome places the lights (Framed, Immersive) it puts them
  back after any AppKit titlebar pass; Compact's and full screen's are
  AppKit's.

### Menu bar
- `NSStatusItem.variableLength` with `MenuBarPanel`/`MenuBarContent`: AppKit's own status item (SwiftUI's `MenuBarExtra` could not close on a second click), opening a Control Center-style panel, not a menu (a `Slider` inside a menu-style extra became a "Phone volume" stepper submenu that opened and closed under the pointer). Icon: the button's template image — Connected `apps.iphone` · Reconnecting swaps two frames of that image · Offline `iphone.slash`; the AI agent's dot (4 pt) is drawn centred in a 6 pt slot the image reserves in every state; while a hand-over waits (MCP-126) the slot draws a 6 pt ring (1.2 pt line) instead, with or without an agent connected.
- `PhonePanelView` (PhonePanel.swift), one component shared with the Deck popover, 300 pt wide, 12 pt inset (P2): header (phone symbol, name — a checkmark pop-up with 2+ phones —, status dot + text, lock, battery; the last-seen line while away) · agent row ("AI agent connected" + **Disconnect**; while a hand-over waits, `hand.raised` and "An AI agent is waiting for you", with Disconnect only while an agent is connected) · one full-width **Sound** module (speaker, "Sound", the phone's %, the `Slider`) · 2×2 modules (134 pt wide, ≥ 62 pt high, 8 pt gap, 12 pt corners): **Focus** (Do Not Disturb / Off), **Ringer**, **Ring Phone** / **Stop Ringing** (Plays a sound / Ringing), **Turn Off Screen** (Screen on / Screen off) · **Now playing** with the chosen app when ≥ 2 sessions play · **Live** rows, each with its own **Dismiss** · **Open <App> on Mac** only while the phone reports an app in front — with a browser in front, the page read on and the phone unlocked it becomes one 50 pt module with two actions (a globe in the accent, **Open <host> on Mac** and the title on a second line; a hairline; a 48 pt button with the browser's icon and a small arrow badge, help "Open <App> on Mac (⇧⌘C)") · one **WINDOWS** row of two normal-text buttons (**Phone Mirror** / **Apps**) · a **gear** at the card's top-right that opens the icon's own menu (**Settings…** ⌘, · **About Contigua** · **Quit Contigua** ⌘Q) anchored under the gear, which a secondary click on the status item also opens under the item, closing the card first. While the phone is away the Sound module carries the one reason and the modules dim with no second line. **Install APK…** is not on the card; it stays in the Phone menu, the Deck's drop and Finder's Open With.
- **Ringer** opens Ring / Vibrate / Silent with the current mode checked (never cycles); its second line names the mode. **Turn Off Screen** says Screen on / Screen off and needs a Phone Mirror. **Volume** is a three-state control: Idle follows the phone, Dragging follows the pointer and ignores echoes with sends capped at 10/s plus the release, Settling shows the sent value until the echo or one second, after which the phone wins.
- The Deck's status pill opens the same view in a `.popover` (one component, one copy, no footer, no gear).
- Nothing is modal: pairing failures are inline in the code sheet.

## 2. Android (Compose + Material 3 Expressive, minSdk 34)

### Theme
- `ContiguaTheme` is a `MaterialExpressiveTheme` (Compose BOM 2026.11.01, `material3` 1.5.0): `dynamicLight/DarkColorScheme(context)` (every supported release has dynamic color), dark from `isSystemInDarkTheme()`, `motionScheme = MotionScheme.expressive()` (Motion below). Colour, shapes and type are passed explicitly, so the expressive theme changes motion only.
- Fallback schemes: generate with Material Theme Builder from **seed `#5B6CF0`** (scheme "Tonal Spot"), paste all roles into `ui/theme/Color.kt`. No other hex in code.
- Typography: default `Typography()`; used styles: `headlineMedium` (onboarding titles), `titleLarge` (status card title), `titleMedium` (list headers), `bodyLarge`/`bodyMedium`, `labelLarge` (buttons), `labelSmall` (grid labels).
- Pairing code: `displayLarge.copy(fontFamily = FontFamily.Monospace, letterSpacing = 6.sp, fontFeatureSettings = "tnum")`, formatted "482 913", color `primary`.
- Shapes: default `Shapes()` (4/8/12/16/28). Status card `extraLarge`, list group `large`; grid app icons are drawn as the system provides them (already masked), no extra clip.
- Buttons: every `Button`, `FilledTonalButton`, `OutlinedButton` and `TextButton` passes `shapes = ButtonDefaults.shapes()` — round at rest, morphing to a small-corner shape while pressed (the expressive press feedback; no other state is drawn by shape) — and so takes the expressive small-button padding (16 dp at the sides). `OutlinedButton` uses material3 1.5.0's own colours (`outlineVariant` border, `onSurfaceVariant` label). The Ring face's Stop uses `ButtonDefaults.shapesFor(64.dp)`.
- Icons: Material Symbols Rounded exported as vector drawables in `res/drawable/ic_*.xml` (no icons-extended dependency).

### Layout & insets
- `enableEdgeToEdge()` in `onCreate`. Every screen = `Scaffold` (default `contentWindowInsets`) and apply `innerPadding`; lists add `WindowInsets.navigationBars` bottom padding + 88.dp under FAB.
- Horizontal margins 16.dp (compact), 24.dp (≥600dp). Vertical rhythm 8/16/24.dp.

### Motion
- Springs, not curves: `MotionScheme.expressive()` (`ui/theme/Motion.kt`), read through `MaterialTheme.motionScheme`; no screen keeps an easing or a duration of its own. Spatial specs move or grow things (default: damping 0.8, stiffness 380; slow: 0.8, 200 — a slight settle), effects specs fade (default: damping 1, stiffness 1600; fast: 1, 3800 — no bounce).
- Status card content: `AnimatedContent` with `fadeIn(defaultEffectsSpec) + slideInVertically(defaultSpatialSpec) { it / 4 }` togetherWith `fadeOut(fastEffectsSpec)`. Onboarding: the progress bar grows on `defaultSpatialSpec`, the pager advances with `animateScrollToPage(…, slowSpatialSpec)`.
- `Settings.Global.ANIMATOR_DURATION_SCALE` is respected through Compose's `MotionDurationScale`: at 0 ("Remove animations") a spring lands on its end value at once and the indeterminate indicator holds still.

### Onboarding
- `Scaffold` without top bar; top: `LinearProgressIndicator(progress = { (page + 1) / 4f }, Modifier.fillMaxWidth())` with `animateFloatAsState`. `HorizontalPager(state, userScrollEnabled = false)`; each page: Column, 24.dp padding, illustration/icon 96.dp at top, `headlineMedium` title, one `bodyLarge` line, actions pinned bottom (`Button` full width primary, `OutlinedButton` secondary).
- Steps 2 and 3 end with one `TextButton` **Skip for now** under the primary action: it finishes onboarding and lands on Home, where the status card names anything still missing (PHONE-11). Welcome and the pair page have no skip; Welcome's own **Get started** is the way on.
- Shizuku page: one `ListItem` in an `OutlinedCard` with leading status icon + `supportingContent` state; button changes per state (**Get Shizuku** / **Open Shizuku** / **Allow**); "How to start it" = 3 numbered `bodyMedium` lines. Ready = `ic_check_circle` tinted `primary`.
- Pair page: indeterminate `CircularWavyProgressIndicator` 32.dp (default colours and wave) + "Waiting for your Mac…" `bodyMedium onSurfaceVariant`. The step bar at the top stays a flat `LinearProgressIndicator`: a page count is not a wait.

### Home
- `LargeTopAppBar(title = "Contigua")` + `exitUntilCollapsedScrollBehavior`; the top bar's overflow (`ic_more_vert`, "More options") holds `DropdownMenuItem`s "Pause connections for 1 hour" and "Pause connections until tomorrow" while connections are on (PHONE-29), then "Export diagnostics" (PHONE-25).
- Status `ElevatedCard(shape = extraLarge)`, padding 20.dp, Row: icon 40.dp · Column(`titleLarge` title, `bodyMedium` subtitle). Colors via `CardDefaults.elevatedCardColors(containerColor = …)`:

| State | Container / content | Icon |
|---|---|---|
| Ready | `secondaryContainer` / `onSecondaryContainer` | `ic_check_circle` |
| Connected | `primaryContainer` / `onPrimaryContainer` | `ic_desktop_mac` + `FilledTonalButton` **Disconnect** (PHONE-28) |
| Needs attention (Shizuku not running, connections off) | `tertiaryContainer` / `onTertiaryContainer` | `ic_warning` + `FilledTonalButton` fix |
| Error | `errorContainer` / `onErrorContainer` | `ic_error` + `FilledTonalButton` retry |

- One left edge: list rows are full-bleed and keep `ListItem`'s own 16 dp start padding; the status card, the "Paired Macs" title and the dividers carry the screen inset (16 dp, 24 dp ≥ 600 dp). No double indent: the first switch label, the card's left edge and the section title all start at 16 dp.
- Switch rows are one `SwitchRow` `ListItem` (headline, optional supporting line, `Switch` at the end; whole row toggles). Order: "Keep running in the background" | `HorizontalDivider(padding vertical 8.dp)` | "Allow connections" (master) and "Allow new pairings" (disabled while the master is off, keeping its value). Notification sharing has no switch here: the Mac holds the only one, and a missing listener grant on the phone is the status card's "Notification access is off" attention item with an **Allow** action.
- Background switch off = `START_NOT_STICKY` and no boot start; the service still starts with the screen's task, and `onTaskRemoved` stops it and calls `stopServer()` on the shell service. On = `START_STICKY` and `BootReceiver` starts it after boot/update. The status card maps off to Ready with `untilTaskClosed = true`, so its subtitle is "Stops when you close Contigua from recent apps." and it has no action; the attention colours are only for Allow connections off and Shizuku problems.
- "Paired Macs" header `titleMedium` `primary`; rows `ListItem` (leading `ic_laptop_mac`, headline name, supporting "Last connected *relative*", trailing `IconButton` overflow → `DropdownMenu` "Disconnect" (the connected Mac only, PHONE-28) then "Forget"), wrapped in `SwipeToDismissBox` (end-to-start, background `errorContainer` + `ic_delete`). Forget → `Snackbar` with **Undo** (4 s) before the key is deleted. Disconnect → the gate is off at once, then the same `Snackbar` ("Disconnected. Allow connections is off.", **Undo**, 4 s).
- Paused (PHONE-29): the Needs-attention card, subtitle "Back on at *time*." (`DateUtils` time; the abbreviated weekday too when not today), action **Turn on now**.
- Quick Settings tile (PHONE-27): `ConnectionsTileService`, icon `ic_deck`, label "Contigua", `Tile.STATE_ACTIVE` with subtitle "Connections on", `STATE_INACTIVE` with "Connections off" or "Back on at *time*"; the subtitle is also the state description. Empty: `bodyMedium onSurfaceVariant` "No Macs paired yet."
- No floating action button: a pairing starts on the Mac and arrives as the prompt (#384).

### Pairing prompt
- Notification channel "pairing", `IMPORTANCE_HIGH`, `NotificationCompat.CATEGORY_STATUS`, title "Pair with *Mac name*?", text "Code 482 913", actions **Allow** / **Deny**, `setTimeoutAfter(120_000)`, `setOnlyAlertOnce(true)`.
- Foreground: `AlertDialog(icon = ic_link, title = "Pair with *Mac name*?", text = code (display style above) + "Check it matches your Mac." bodyMedium, confirmButton = TextButton("Allow"), dismissButton = TextButton("Deny"))`.
- Under the hint: "Expires in *m:ss*" `bodyMedium` monospaced `onSurfaceVariant`, ticking at 1 Hz (PHONE-8). The code carries `contentDescription = "Pairing code 4 8 2 9 1 3"` and `liveRegion = Polite`; with notifications off a `bodySmall` line says "Notifications are off, so this request shows only while Contigua is open."

## 3. App icon brief

**Mac (macOS 26 layered icon, Icon Composer, 1024×1024 canvas, system rounded-rect mask).** Background layer: linear gradient top-left → bottom-right using the brand light stops (`#6A7BFF` → `#9B6BFF` → `#3FD0E0`). Middle layer ("window"): a white rounded rectangle 600×440 at (212, 300), radius 56, 22 % white fill with a 6 pt white 60 % stroke and three 28 pt dots (white 70 %) at top-left — a Mac window. Foreground layer ("phone"): a solid white rounded rectangle 260×470 at (470, 330), radius 64, rotated −8° about its center, overlapping the window's right edge, with a 2×3 grid of 56×56 radius-14 squares in `#6A7BFF` at 85 % (apps) and a 90×10 capsule speaker at top. Enable Liquid Glass on the foreground layer (specular + shadow on, translucency 20 %); dark and tinted variants derive automatically — the phone stays white, the gradient drops to the dark stops.

**Android adaptive (108×108 dp, 66 dp safe circle).** Background: `<gradient android:type="linear" android:angle="315">` (top-left → bottom-right) `#6A7BFF` → `#9B6BFF` → `#3FD0E0` (center color = middle stop). Foreground vector, all white: window outline = rounded rect 52×38 dp at (22, 32), radius 6, stroke 3 dp, three 2.5 dp dots at its top-left; phone = filled rounded rect 24×42 dp at (52, 36), radius 6, rotated −8° about (64, 57), with four 6×6 dp radius-1.5 holes cut out (2×2 grid, `fillType="evenOdd"`). Everything stays within the 66 dp circle. Monochrome: same foreground paths, single `#FFFFFF` fill, no gradient, window stroke 3.5 dp.

## 4. QA checklist (verify from screenshots, light **and** dark)

**Mac — Welcome:** plain window background, no toolbar · one glass card, centered · icon + "Contigua" + "Your Android apps, on your Mac." · 3 steps with symbols, "How?" link · single prominent **Find my phone**.
**Mac — Nearby:** "Nearby" glass rows with name, model, **Pair** (prominent), no device ids · no footer · empty state shows spinner + two lines, no other content.
**Mac — Code sheet:** title names the phone · the code large and monospaced, 3+3 grouping · one state line under it, no raw error codes · **Cancel** always reachable (except while pairing finishes) · no input fields, no OK/submit button.
**Mac — Deck (phone):** toolbar: one group packed at the left (traffic lights, the status pill — green dot alone when
connected, plus lock while locked and the battery glyph + % — then the phone's own name (not the model)), one at the
right (**Phone**, the Settings `gearshape` opening Settings, ⌘,, then the search field with caret) · nothing between
the groups ·
grid ≤ 56 pt icons (generated initial tile when the phone has none), one-line labels, equal 20 pt side insets, the scroll bar never over a tile · at most one cell highlighted in accent tint · while an agent owns a window or a hand-over waits, an **Agents** section above the page (one glass row per window: icon, name, where it is, **Show** · **Keep** · **Close**, or **Show** · **Done** · **Close** for "Waiting for you"), and none otherwise · offline/reconnecting: dimmed grid + chip, banner only when action is needed · one cell per launch target: a package with two launcher activities is two cells, each keyed by its activity, and a cell with no label falls back to the package's last part (a repeated key draws nothing).
**Mac — Banner:** one line, one trailing button at most, never a reason code.
**Mac — App window:** three styles (View ▸ Window Style, ⌥⌘F cycles them; remembered per app package; no stored choice, or one this build does not know, = Framed): **Framed** (default) = the stream inside a 38/5 pt frame (a 21 pt window radius, a 12 pt picture radius, a 0.5 pt hairline, a 1 pt rim, a 10 pt top highlight, the system material, the app's name and the phone's in the system label colour, our traffic lights and controls); **Compact** = a standard window: the stream under AppKit's own opaque title bar, the system's title "<App> (<phone>)" (the phone's name alone in the Phone Mirror) and lights, our controls in its trailing accessory (Phone Mirror: Back · Home · Recents and Live Text); **Immersive** = the stream alone, the lights and controls in a clear-glass pill that fades in after a rest in the top-left hot zone; switching grows or shrinks the window by the difference, the stream keeps its place; full screen looks the same in every style — the stream fills the screen and the window's own native title bar comes down with the menu bar; · the **disconnection overlay** above over the whole window while the picture is stalled or the link is down.
**Mac — Settings:** one source list (Phones first, then General · Input · Automation; no tabs) · the chosen page is the detail · General ends with what this copy can do · Forget is red and last.
**Mac — Menu bar:** status line first · items in the order listed · icon changes with connection state.
**Android — Onboarding:** progress bar at top advances per step · no swipe between pages · one primary button per page · Shizuku row shows current state text + matching button · the pair page waits, with no button.
**Android — Home:** large title collapses on scroll · status card color matches the table for each state · "Keep Contigua running", "Allow connections" and "Allow new pairings" switches · Paired Macs rows with last connected · a top-bar overflow with the two pause items (while connections are on) and "Export diagnostics" · the Connected card's **Disconnect** · a paused card reads "Back on at *time*." with **Turn on now** · no FAB · content not under status/nav bars.
**Android — Pairing prompt:** heads-up notification with code + Allow/Deny · in-app dialog code in large monospace, grouped 3+3.
**Copy (all):** sentence case · no "virtual display/stream/HMAC/port" outside diagnostics · max one helper line per element.
