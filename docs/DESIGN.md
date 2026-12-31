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
- A window on a state's colour takes that colour's own appearance (`preferredColorScheme(look.scheme)`): the toolbar's glass follows the window, and dark glass on a light colour cannot be read.
- A list runs to its container's edges with its padding inside the scroll, and each row goes soft where something floats over it or the edge would cut it (`softEdges()` on the scroll view, `softens()` on the row, `SoftEdge.swift`): whole for its own 8 pt of padding, then up to 7 pt of blur and gone 28 pt later, 56 for a tall tile, 20 where the edge clips. The system's scroll edge effect is not used on the colour: it lays a flat band with a line over the grain.
- Static surfaces: `.glassEffect(.regular, in: .rect(cornerRadius: R))`. Things the user clicks/hovers that are themselves glass (rows, chips): `.glassEffect(.regular.interactive(), in: …)`.
- Group adjacent glass elements in `GlassEffectContainer(spacing: 8)`; give morphing elements `.glassEffectID(id, in: ns)` with a `@Namespace var ns`.
- Buttons: the one primary action per screen = `.buttonStyle(.glassProminent)` (accent-tinted); everything else = `.buttonStyle(.glass)`. Destructive = `.glass` + `role: .destructive`. Primary uses `.controlSize(.large)`, row buttons `.controlSize(.small)`.
- AppKit-hosted bits (launcher `NSPanel`, the Immersive pill): `NSGlassEffectView` with `cornerRadius` set, SwiftUI content as its `contentView` via `NSHostingView`. Inside a stream window the content is AppKit instead (`GlassPillView` in `GlassHosting.swift`: an `NSStackView` of spinner, 13 pt semibold line and one 24 pt ink button, on glass tinted 88 % with the state's colour), so the window path links no SwiftUI (docs/design/window-host.md). Multiple adjacent ones go in `NSGlassEffectContainerView`.
- Reduce Transparency / Increase Contrast: rely on system fallback; do not add custom fallbacks.

### Motion
- Default: `.smooth(duration: 0.3)`. Appear/expand: `.spring(response: 0.32, dampingFraction: 0.86)`. Dismiss: `.easeIn(duration: 0.15)`.
- List rows insert/remove: `.transition(.opacity.combined(with: .move(edge: .top)))`.
- Status text changes: `.contentTransition(.numericText())` for numbers, `.contentTransition(.opacity)` for labels.
- Reduce Motion (`Motion.reduce`/`Motion.duration` in `macos/Sources/ContiguaWindowHost/MotionReduce.swift`, Foundation only so the stream windows link no SwiftUI; `Motion.animation` in `Motion.swift`): every transition, scroll and menu-bar card fade draws its end state at once, moves become opacity-only, and the card's 0.12 s open/close is 0 s (panel.md PANEL-4). A Deck banner that appears is also spoken once, with its detail, throttled to one announcement per distinct text in 2 s (`BannerAnnouncer`).
- Pulses: the status item's two-frame pulse of the mark **stays** while reconnecting, because it is the icon's only way to say so (panel.md PANEL-1/PANEL-25). The Deck chip's reconnect `symbolEffect(.pulse)` and the pairing sheets' success `bounce` are decoration and stop under Reduce Motion; the orange dot and the green checkmark still appear.

- **Motion and touch** (the Mac window, DECK-13; `DeckMotion`). Nothing bounces, nothing jumps, and a press changes a shape rather than its place. Moves take 0.34 s, answers to the pointer 0.16 s, both `.smooth`. Under Reduce Motion each draws its end state, and what comes or goes only fades.

| Element | Under the pointer | Pressed | Comes and goes |
|---|---|---|---|
| Page | | | the list comes forward from 102 %, the page behind it from 98 %, both fading |
| A file over the window | what takes no file steps back to 28 %; a person's row that takes it has its own dotted area, radius 18; a 2.5 pt dotted edge in the ink, radius 22, marks each area, the page and the apps, the one under it filled 14 %; one glass pill says where it goes | the app under it lifts; the pill goes over it, whole in the window, and says "Drop to share with <App>" | the pill goes on as the transfer; an app with several share screens opens its picker from its icon, a panel (12 % of the ink) with no line of its own (SHARE-27) |
| Mark and headline | while looking, the O drifts | pulled, the O follows less and less, at most 1.4 times the mark's height, and returns in 0.38 s without overshoot, with a tick; clicked, it turns through the circle into its next shape (DECK-42) | the mark grows from 52 to 148 pt and moves to the middle when nothing is left to list, and back; the words cross-fade |
| Notification row | a 10 % wash of the ink, radius 18 | a 20 % wash, and its shape sinks towards the circle | grows from 86 %, its shape swelling out of a circle; fades at 96 % |
| Pill | 22 % lighter; an outlined one fills 16 % | squares up to 28 % of its height | |
| Copy, Reply | | | **Copy** says "Copied" for 1.6 s, its tick drawing itself; the reply field takes the row's own place, its send shape swelling with the first letter, then "Sent" |
| N more | | | the rows open in place, going soft at both edges; the number rolls |
| Phone chip | a 20 % wash from 12 % | a 28 % wash, radius 10 from 17; it stays while its controls are open | fades with the link |
| Photo, screenshot | its shape opens into a square that shows all of it, 0.28 s; with the keyboard focus too, with a second 2 pt line in the ink 4 pt outside | 95 % | grows from 86 %; the others slide; dragged, it is the square, the page stays and the dotted area is the apps alone |
| App icon | rises to 110 % from its foot; one glass pill over the line has its name, and flows to the next app with the pointer, taking each name's width in 0.24 s | 92 % | grows from 86 %; the dot of an open one grows; dragged, it is the icon at 48 pt |
| Pages | as an outlined pill, round | as a pill | grows from 90 %; its list opens from it, a panel (12 % of the ink) with no line of its own, its rows as the list of apps; dragged, a page is its site on a pill |
| Pick up | as a pill | as a pill | grows from 90 % at its end of the line |
| App in the list | a 12 % wash | a 24 % wash, radius 12 | fades; the selection's ink fades between lines |

### Deck (one window; Welcome, Nearby and Phone are its states)
Spec of every state, copy and transitions: [design/mac-redesign.md](design/mac-redesign.md) §3. Values:
- `Window("Contigua", id: "deck")`, 760×600, from 700×572 to 900×660, `.windowResizability(.contentSize)`, no full screen (DECK-24, DECK-25); the standard titled
  window with the macOS 26 glass toolbar. No custom window backgrounds except the look pages.
- **Look pages** (`LookStage`, DECK-17, PAIR-41): the state's colour and grain edge to edge under a clear toolbar with no title, 32 pt inside, 24 pt between; a 32 pt expanded headline at the state's weight; the button is the ink as a 44 pt pill (30 pt in a row). Reduce Motion holds the grain and the mark still.
- **Welcome** (pink): the QR code, 148 pt on a white 28 pt-radius tile, "Scan with your phone", **Find my phone**.
- **Nearby** (light blue): the mark, 96 pt and 56 pt once a phone is there, its O drifting to the C and back every 1.8 s; the headline after 0.4 s with no phone; rows at most 440 pt wide on 10 % of the ink, radius 24: a 44 pt cookie with `iphone.gen3`, name `.title3.bold`, model or **Pair again** `.subheadline`, then **Pair**, **Pair Again…** or "Paired". Yellow with Local Network denied.
- **Setup** (yellow, light blue while starting): the mark and PAIR-41's line.
- **Phone mode pages** (DECK-13): the state's colour and grain edge to edge under a clear toolbar; everything on it is in the ink, and a panel is 12 % of the ink, radius 18.
- **Catch-up page** (DECK-26, DECK-40): 26 pt sides, 18 pt between its parts. The mark, 52 pt, and the 32 pt headline; a 34 pt chip at the right with lock, battery and the controls' sign, 14 pt bold; with nothing to list the same mark at 148 pt over the headline, in the middle. Two columns, 1.25 to 1, 26 pt apart, under 13 pt bold titles. **Waiting for you**: 54 pt rows: a 44 pt shape with a 17 pt initial and the app's icon at 20 pt on its corner, title 14.5 pt bold with a count in an ink pill, one 13 pt line, a 30 pt pill; progress is a 4 pt line that waves 3 pt up to where it is; the button for the rest is the pill's outline, 1.6 pt; **Other** (DECK-47) wears a plain circle, at rest. **Just taken** (PHOTOS-10): two by two squares 10 pt apart, as large as the column and the height let them be, at half the shape's swell, a 2.5 pt ink edge. The last line: 48 pt icons, 8 pt apart, a 5 pt dot under an open one, as in the list; **Pick up** a 44 pt pill at its end.
- **List of apps** (DECK-8): 50 pt lines, a 36 pt icon, 14.5 pt bold; the selected one is the ink, radius 18, its words in the ground's colour.
- **Phone mode toolbar:** (the chip and Back on the list only) `navigationTitle` = the phone's user-visible name (Settings > About phone; the model only when the phone has none — it arrives as `welcome.device.name`);
  `ToolbarItem(.status)` pill, `.caption`, 10 pt horizontal padding, ≥ 28 pt high: 7 pt `circle.fill` (green connected, secondary connecting/offline, orange reconnecting with
  `.symbolEffect(.pulse)` or pair again). **Connected shows the dot alone** (the title names the phone); every other state adds its text. When connected: `lock.fill` `.secondary` only
  while the phone is locked (unlocked shows nothing), then the battery glyph for the level — `battery.0/25/50/75/100percent` by nearest quarter, `battery.100percent.bolt` while
  charging — and the `%` `.monospacedDigit()`, `.secondary`, `.red` below 13 % when not charging. Tooltip: "Connected, phone locked, battery 24 %".
  The pill is a button: it opens the phone controls (the menu bar panel's shared `PhonePanelView`) in a `.popover`, so the same
  P3 tiles (Do Not Disturb, Ringer, Ring/Stop Ringing, Hotspot), the volume slider, the Now Playing picker and the window actions are one click away in the Deck.
  `ToolbarItem(.primaryAction)` **Phone** (`iphone.gen3`); `.searchable(placement: .toolbar, prompt: "Open an app")`.
- **Header groups** (at every width): one group packed at the left — traffic lights, then the connection
  chip (`ToolbarItem(.navigation)`; `.status` would float it in the middle of the toolbar on macOS), then the
  `navigationTitle`; one group packed at the right — **Phone**, the Settings gear (`gearshape`, SettingsLink,
  "Settings", ⌘,), then the search field (`DefaultToolbarItem(kind: .search, placement: .primaryAction)`;
  macOS pins a `.toolbar` search field at the trailing end of a window toolbar, so it renders last whatever
  order the toolbar content declares). Nothing floats in the middle: the system's own leading/trailing
  placements pin the groups to the edges.
- **Banner:** `Label(text, systemImage: "exclamationmark.circle.fill")` `.callout.weight(.semibold)`, padding 12, on the ink panel, at most
  one trailing 30 pt ink pill, below the toolbar; one banner at a time.
- **Icons** come
  from the phone, cached per phone (device id + package). While one is on its way: a 64 pt `.quaternary` rounded square.
  When the phone has none (or the link is down): a generated tile — rounded square (13, continuous) with a top→bottom
  gradient of a hue derived from the package name (FNV-1a, so it is stable), the app's initial in
  `.system(size: 26, weight: .semibold, design: .rounded)` white. Never pixel art.
  Offline/reconnecting: `.opacity(0.5)`, not clickable. No matches: "No apps match “query”" `.callout .secondary`,
  height 120; a phone with no launchable apps: "No apps on this phone." in the same place.
- **Pins:** at most eight, in pin order, from an app's context menu (**Pin** / **Unpin**; the ninth is disabled with the help
  tag "You can pin up to eight apps."). With 2+ phones the title is a menu of the remembered phones (the one in use checked;
  **Phone Settings…** opens Settings) and the window's own title is empty; with one phone it is the phone's name.
- **Agents (DECK-36):** while an agent keeps a window hidden or a hand-over waits, above the page: a 13 pt bold
  title ("Agents", 6 pt to the rows) at the 16 pt inset the banner uses,
  10 pt under the toolbar or banner, then the rows, 8 pt apart: HStack(spacing 12) the
  app's icon 22 pt (5 pt continuous corners; `sparkles` `.secondary` with none) · the name `.body` (one line, middle
  truncation) over where it is (`.subheadline .secondary`: "On screen", or "Hidden" for a window an agent opened with
  `hidden: true`, MCP-127, or "Waiting for you" while a hand-over waits, MCP-126) · Spacer · **Show**, **Keep**,
  **Close** (**Show**, **Done**, **Close** while waiting; Done's help tag is the strip's), each
  a 30 pt ink pill with a help tag. Row padding 12 × 8, ≥ 44 pt, on the ink panel. No accent, badge or animation of its own; it appears and goes
  with the Deck's row transition. VoiceOver reads a row as one element ("Chrome, On screen", hint "Opened by an AI
  agent") whose actions are the row's three buttons. Never dimmed with the page.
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
- Code: the six digits, 3+3, `.system(size: 26, weight: .bold).width(.expanded)` in "in touch"'s ink on its blue, each in a 48 pt shape of its own (`CoShape.of`, the same as on the phone), 5 pt apart and 10 more in the middle; they arrive and move as on the phone (`PairingMoves`, PAIR-4), and stand still under Reduce Motion. Nothing is typed: no field, no boxes, no submit.
- Line while comparing: "Same code? Tap Allow on your phone." `.headline`. Before the code arrives: spinner + "Contacting *phone name*…".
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
- **Disconnection overlay (stall and link down):** the whole content view — Framed's bar included; Compact's title bar is AppKit's, above it — as one sheet of the
  shared cover (WIN-65): the last frame blurred under a 0.55 black dim, with the Co mark (74 pt, its O wandering apart) and "Reaching…"; then flat plum
  (`CoLook.offline`), the O gone, and "Out of reach". One headline, expanded system face, 26 pt down to 15 pt. No buttons; the
  traffic lights and the bar's controls ride above it, and every other click is the overlay's (the stream is frozen). It comes with the picture's state: 1.5 s
  of silence, or 1 s after the link drops ("Out of reach" at 15 s); a frame or the reconnect takes it away.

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
- The one Settings window (SET-WIN-07): 720×560 pt, a 240 pt source list and a 480 pt detail, placed and remembered as SET-WIN-09 says. The source list's first group is **Phones** — one row per remembered phone with its name, state and the in-use mark, then **Add Phone…** — and its second is **This Mac** with **General**, **Input** and **AI agents**, each icon on its own shape in the connected blue and pink, swapped on the selected row. There are no tabs: choosing a row shows that page in the detail and names the window. `Form` + `.formStyle(.grouped)` in the detail.
- General (SET-WIN-13): **Open at login**, **Show in menu bar**, **Show phone apps in the Dock** · **Share clipboard with your phone** with its one line · **Show phone files in Finder** (only when this build and signature support it) with its one line · **Windows**: **Density**, **Show controls after**, and any **Density by app** · last **Not available in this build** (SET-WIN-10): uniform status rows with short trailing status, caption reason, and help tag for any unavailable shipped capability (**Show phone files in Finder** and **Spotlight for phone apps** when CoreSpotlight refuses this launch), with one footer carrying the signature's Local Network sentence and the one signing-guide link.
- Input: **Secondary click** and **Hover over Android apps**, each explained by its help tag.
- AI agents: **Allow AI agents to control your phone** and its one line; while on, **Agents connected** with **Disconnect**, and **Connect an AI agent** with **Copy setup** (SET-WIN-12, MCP-15), above them **Let agents read notifications** and **Let agents read the phone's clipboard** (SET-WIN-15).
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
- `NSStatusItem.variableLength` with `MenuBarPanel`/`MenuBarContent`: AppKit's own status item (SwiftUI's `MenuBarExtra` could not close on a second click), opening a Control Center-style panel, not a menu (a `Slider` inside a menu-style extra became a "Phone volume" stepper submenu that opened and closed under the pointer). Icon: the button's template image, the mark (§3) 15 pt high — joined while connected · apart while looking or needing something, and Reconnecting swaps two frames of it · gone while offline; the AI agent's dot (4 pt) is drawn centred in a 6 pt slot the image reserves in every state; while a hand-over waits (MCP-126) the slot draws a 6 pt ring (1.2 pt line) instead, with or without an agent connected.
- `PhonePanelView` (PhonePanel.swift), one component shared with the Deck popover, 300 pt wide, 12 pt inset, in the state's colours: `PanelCard` puts it on `NSGlassEffectView`, radius 26, tinted 88 % with the state's colour; the popover is a panel, the flat colour with 12 % of the ink, and holds only the volume line, the four controls and the chosen app (PANEL-18). Words are `CoLook.wordsOnGlass` (white on the dark colours, the ink on the light ones); shapes and pills are the ink. Top to bottom: header (the live mark 36 pt high, the state's words in expanded `.title3`, then the name — a checkmark pop-up with 2+ phones —, battery and lock in `.caption`; the last-seen line while away) · agent row ("AI agent connected" + **Disconnect**; while a hand-over waits, `hand.raised` and "An AI agent is waiting for you", with Disconnect only while an agent is connected) · the volume line (speaker, or a Mac while the sound plays here, the `Slider`, the phone's %) · four controls in one row (one width, 8 pt gap): a symbol on a 52 pt shape over its words, **Do Not Disturb** (flower), the ringer's mode (cookie), **Ring Phone** / **Stop** (burst), **Hotspot** or the step it is at (clover); a circle at 22 % ink at rest, the shape in solid ink when on, part of the way between on hover and press (`PanelShape`) · the chosen app when ≥ 2 sessions play · **Live** rows, each with its own **Dismiss** and a wavy progress line · **Open <App> on Mac** only while the phone reports an app in front — with a browser in front, the page read on and the phone unlocked it becomes one 50 pt module with two actions (a globe in the ink, **Open <host> on Mac** and the title on a second line; a hairline; a 48 pt button with the browser's icon and a small arrow badge, help "Open <App> on Mac (⇧⌘C)") · two ink pills, **Mirror** / **Apps**, and **Pages** while there are any, whose corners square a little under the pointer · a **gear** at the card's top-right that opens the icon's own menu (**Settings…** ⌘, · **About Contigua** · **Quit Contigua** ⌘Q) anchored under the gear, which a secondary click on the status item also opens under the item, closing the card first. A control that cannot act is dimmed to 40 % and says why in its help tag and VoiceOver hint only. **Install APK…** is not on the card; it stays in the Phone menu, the Deck's drop and Finder's Open With.
- **Ringer** opens Ring / Vibrate / Silent with the current mode checked (never cycles); its symbol follows the mode. **Screen** is on while the phone's screen is off, and needs a Phone Mirror. **Volume** is a three-state control: Idle follows the phone, Dragging follows the pointer and ignores echoes with sends capped at 10/s plus the release, Settling shows the sent value until the echo or one second, after which the phone wins.
- The Deck's status pill opens the same view in a `.popover` (one component, one copy, no footer, no gear).
- Nothing is modal: pairing failures are inline in the code sheet.

## 2. Android (Compose + Material 3 Expressive, minSdk 34)

### Theme
- `ContiguaTheme` is a `MaterialExpressiveTheme` (Compose BOM 2026.11.01, `material3` 1.5.0): `dynamicLight/DarkColorScheme(context)` (every supported release has dynamic color), dark from `isSystemInDarkTheme()`, `motionScheme = MotionScheme.expressive()` (Motion below). Colour, shapes and type are passed explicitly, so the expressive theme changes motion only.
- Fallback schemes: generate with Material Theme Builder from **seed `#5B6CF0`** (scheme "Tonal Spot"), paste all roles into `ui/theme/Color.kt`. No other hex in code but the one look's (Home below).
- Typography: default `Typography()`; used styles: `titleLarge` (a Mac's name), `titleMedium` (chip, buttons), `bodyLarge`/`bodyMedium`, `labelLarge` (buttons), `labelSmall` (grid labels).
- Pairing code: Roboto Flex Wide bold at 26 dp, whatever the font scale, in the shape of its digit (`CoShape.of`).
- Shapes: default `Shapes()` (4/8/12/16/28). Grid app icons are drawn as the system provides them (already masked), no extra clip.
- Buttons: every `Button`, `FilledTonalButton`, `OutlinedButton` and `TextButton` passes `shapes = ButtonDefaults.shapes()` — round at rest, morphing to a small-corner shape while pressed (the expressive press feedback; no other state is drawn by shape) — and so takes the expressive small-button padding (16 dp at the sides). `OutlinedButton` uses material3 1.5.0's own colours (`outlineVariant` border, `onSurfaceVariant` label). The Ring face's Stop uses `ButtonDefaults.shapesFor(64.dp)`.
- Icons: Material Symbols Rounded exported as vector drawables in `res/drawable/ic_*.xml` (no icons-extended dependency).

### Layout & insets
- `enableEdgeToEdge()` in `onCreate`. Every screen = `Scaffold` (default `contentWindowInsets`) and apply `innerPadding`; lists add `WindowInsets.navigationBars` bottom padding + 88.dp under FAB.
- Horizontal margins 16.dp (compact), 24.dp (≥600dp). Vertical rhythm 8/16/24.dp.

### Motion
- Springs, not curves: `MotionScheme.expressive()` (`ui/theme/Motion.kt`), read through `MaterialTheme.motionScheme`; no screen keeps an easing or a duration of its own. Spatial specs move or grow things (default: damping 0.8, stiffness 380; slow: 0.8, 200 — a slight settle), effects specs fade (default: damping 1, stiffness 1600; fast: 1, 3800 — no bounce).
- The home's headline: `AnimatedContent` with `fadeIn(defaultEffectsSpec) + slideInVertically(defaultSpatialSpec) { it / 4 }` togetherWith `fadeOut(fastEffectsSpec)`.
- `Settings.Global.ANIMATOR_DURATION_SCALE` is respected through Compose's `MotionDurationScale`: at 0 ("Remove animations") a spring lands on its end value at once and the indeterminate indicator holds still.
- Depth (PHONE-33, `ui/theme/Depth.kt`): what is behind a sheet, a page or the pairing card scales to 0.92 and blurs by 20 dp, like the wallpaper behind an opening app; behind a sheet or page it also darkens by 32 %. The ground does not scale, so no edge shows. Sheets and Your Computers are one `Drawer`, moved by one `Rise`: a finger, the back gesture and the springs all move its `depth`, and everything reads it: the drawer's place, the scale, the blur, the dark, and the mark's O, which leaves the C as Pause rises. A drawer is heavy: it rises, falls and returns on `slowEffectsSpec`, which has no bounce, and a throw down adds at most 3 of its heights a second. The spring ends within a pixel, not the library's hundredth short, and carries a finger's upward speed as far as it can stop in time. Past its top it nears 12 dp, from the finger's own speed and then less and less; it moves all of a piece, and its surface goes on that far below the screen. Corners 32 dp at the top; Your Computers has them only on its way.
- Touch (PHONE-34): a pressed `CoButton` scales to 0.97 × 0.95 and wears `ScallopedPill` (28 dp waves, 4 dp deep); a pressed badge (the switches, the Macs chip) scales to 0.86 and becomes another shape, `CoShape.pressed`, or its own when it is off, and a switch turns 0.9 rad as it opens. The mark's O shrinks to 0.88, turns 45° and goes from eight lobes to five deeper ones. While held, the new shape goes round once in 4 s; a quick tap still gets 90 % of the way before it springs back. Joined, the O gives 0.4 of the drag and comes free 16 of the mark's units out. All on `fastSpatialSpec`.
- Haptics (`ui/theme/Feel.kt`): every one the app has is a `Feel`, written in the motor's own primitives (clicks, ticks, thuds, rises), with a predefined effect for a phone that lacks them. Say what happened through `LocalHand`; never call the vibrator or `LocalHapticFeedback` from a screen. A pressable thing takes `Modifier.clicks()`: `PRESS` at full strength on the way down, before anything knows whether it is a tap, and `RELEASE` at 75 % on the way up. Two clicks with no gap are one that hits harder; the big ones have that and a thud, with the motor to themselves until it has been felt. `Turns` gives each its time on the motor: a press cuts in, a release waits up to 120 ms, ribs and bumps give way. A drag runs over ribs (`Ribs`), and strength follows speed or strain. Sent as `USAGE_TOUCH`, so the phone's touch feedback setting scales or silences all of it. The back gesture has the system's own.

### The first run
- The opening and Add a computer (PHONE-35, `SetupOpening`): films drawn from one time each (`SetupFilm.kt`: `OpeningFilm`, `MacFilm` and `AddFilm` have the times), in film units: 390 to the screen's width, or 844 to its height if that makes them smaller. Pink, then `CONNECTED` once the drop has landed at 0.34 s; the O is in the C at 1.26 s, the words rise from 1.3 s, **Get started** is whole at 2.21 s. "Contigua" is as wide as the page, up to 72 sp, and the motto 27 sp Medium. Get started takes the stickers into the O in 0.22 s and shrinks the screen into the Dock's icon by 0.62 s, on `LOOKING`.
- Add a computer (PHONE-37, `AddComputer`), in setup and over Your Computers: `LOOKING`, a 32 sp headline, then for each way its picture (390 by 262 film units, as wide as the screen where the height allows; side by side from 600 dp) over a 20 sp wide bold name and one `bodyLarge` line. The Mac moves for 5.2 s and stays at "Found it" while the browser's 6.4 s play: the phone leans in from the screen's edge, reads the code at 1.75 s, both turn `CONNECTED`, and the O leaps from the phone into the page's C at 3.15 s, with the click of `JOINS`.
- The toys (`Toys` in `SetupToys.kt`, plain numbers with their own test): eight stickers 24 to 38 units in radius, in the other three looks' colours. They burst into place on a spring of 92 with a drag of 11, then float on 16 and 1.9, so a throw (at most 2,600 units a second) wanders home; edges give back 72 %. One that gets nowhere for 0.25 s goes home over the mark and the others. The O goes home on 260 with a drag of 9, clicks within 12 units, and its ring pushes the stickers at up to 520. The C gives 0.3 of the drag. Felt: a rib every 11 units of drag, harder the faster; a bump over 70 units a second, full at 540; the O's strain every 5 units until `FREED`, then `SNAP`; a `WOBBLE` at each swing of the C. The films have a `SCORE` each, by time: the drop lands with a thud, the C is drawn like a zip, the O drops in with a blast of three clicks and a thud, whose echoes die away over a second.
- The list (`SetupList`): the 104 dp mark, the home's headline (`StatusWords`), the steps, one or two `CoButton`s at the bottom (**Later** outlined). Yellow, the O going into the C as it opens once a Mac is paired, light blue when nothing is left. The ground changes on `slowEffectsSpec`, and the list and the home fade in on the same.
- A row: a 44 dp shape, `titleMedium`, and under the next one at most one short `bodyMedium` line. Done is a cookie with a tick, which grows by 18 % and settles as it lands, with a `Confirm` haptic; next is a clover that turns and becomes another shape and back every 2.8 s; the rest are plain circles at 18 % with their words at 75 %, which still read at 4.5:1.

### Home
- The one look (design/one-look.md), in `ui/theme/Look.kt`: `CoLook` (ground, ink and headline weight per state; `homeLook` maps the status), `CoShape`, `CoMark`, `Modifier.coGround` (the flat colour and its grain) and `WideFamily`, Roboto Flex at its widest (`res/font`, cut to Latin, Greek and Cyrillic and the weights 300–800; licence in `res/raw`). Other scripts fall back to the system font.

| State | Look | Mark |
|---|---|---|
| In touch | `CONNECTED` | joined |
| Ready | `LOOKING` | apart, drifting |
| On a break | `PAUSED` | apart |
| Turned off | `PAUSED` | gone |
| Macs can't see this phone | `NEEDS_YOU` | gone |
| Every other problem | `NEEDS_YOU` | apart |

- One column, inset 24 dp (32 dp ≥ 600 dp), its top half at the top and its switches and button at the bottom; it scrolls when it does not fit. Top row 64 dp: the Macs chip (40 dp cookie badge, `titleMedium`, chevron) and the overflow. Mark 104 dp; headline 42 sp, or 32 sp when a word is longer than 9 letters; an optional `titleMedium` line.
- Switch tiles: 72 dp badge, icon 42 % of it, `labelLarge` name; on = the switch's own shape filled with ink, off = a circle at 18 % ink. The whole tile toggles; the full name and the hint are its semantics.
- The grain moves about eight times a second in every state but those whose mark is gone, and only in front.
- `CoButton`: full width, ≥ 56 dp, a pill, **Pause** with `ic_pause` 20 dp before the word, ink on ground; swapped on a sheet, outlined 2 dp for the quieter answer. A question is a `Drawer` in the ink colour, at most 640 dp wide.
- Snackbars follow a finger down or sideways and fade as they go (`Modifier.flicksAway`, `ui/theme/Flick.kt`): away at 48 dp or 600 dp/s, back otherwise on `defaultEffectsSpec`.
- Menus (`CoMenu`): the ink colour, 28 dp corners, flat; each item a 20 dp icon and a bold `titleMedium` word in the ground colour.
- Your Computers: rows with a 64 dp cookie badge, `titleLarge` name and one line (**In touch** is bold, after the 20 dp mark), in a `SwipeToDismissBox` (end-to-start); **Add a computer** filled at the bottom (a full page of its own), **Forget all** outlined under it. Forget → `Snackbar` with **Undo** (4 s) before the key is deleted.
- The system bars' icons are dark on every ground but blue (`SystemBarIcons`), whatever the phone's theme.
- Quick Settings tile (PHONE-27): `ConnectionsTileService`, icon `ic_mark`, label "Contigua", `Tile.STATE_ACTIVE` with subtitle "Connections on", `STATE_INACTIVE` with "Connections off" or "Back on at *time*"; the subtitle is also the state description.
- No floating action button: a pairing starts on the Mac and arrives as the prompt (#384).

### Pairing prompt
- Notification channel "pairing", `IMPORTANCE_HIGH`, `NotificationCompat.CATEGORY_STATUS`, title "Pair with *Mac name*?", text "Code 482 913", actions **Allow** / **Deny**, `setTimeoutAfter(120_000)`, `setOnlyAlertOnce(true)`.
- Foreground: a card in "in touch"'s ink with its blue for words and shapes, 32 dp corners, 24 dp inside: "Pair with *Mac name*?" 28 sp wide bold; the six digits three and three, each growing from a small circle into its shape 60 ms after the last, then moving in turn in the way of its shape (`PairingMoves`, PAIR-4: the same numbers on the Mac and the page); "Same code? Tap Allow." `titleMedium`; **Deny** outlined and **Allow** filled, side by side (`CoButton`).
- Under the hint: "Expires in *m:ss*" `bodyMedium` with tabular figures, ticking at 1 Hz (PHONE-8). The code carries `contentDescription = "Pairing code 4 8 2 9 1 3"` and `liveRegion = Polite`.

## 3. The mark and the app icon

One line draws a C and an O. The C is the Mac, the O is the phone, and where the O sits says how the two are:
**joined** (connected), **apart** (looking, or something is needed) or **gone** (offline).

The numbers, y down: the C's centre line is `M49,33.5 A20.5,20.5 0 1 0 36,71 H69`; the O is a circle of radius 14
at (69, 57) with 8 lobes of 10 %, moved by (29, −13) when apart. The line is 12 wide with round ends, 9 in the menu
bar and 10 in Android's small icon, so the O keeps its hole. `CoMark` (`ContiguaWindowHost/CoMark.swift`) draws it on
the Mac.

**Mac.** `macos/Resources/AppIcon.icon`, an Icon Composer package: a flat `#2A2BEB` ground and two glass layers in
`#FFC4E9`, the O over the C, clear enough (25 %) that the end of the C shows through it. In dark the ground is `#0E0E4D` under the
same ink; tinted, the mark is white before the system tints it. `bundle.sh` compiles it with `actool` (Xcode), and the system lights it and derives the
clear variants.

**Android.** An adaptive icon with the same two colours, the mark at 0.66 inside the 66 dp safe circle, and a
monochrome layer for themed icons. `ic_mark` is the 24 dp version for notifications, the tile and the share sheet.

## 4. QA checklist (verify from screenshots, light **and** dark)

**Mac — Welcome:** pink to every edge, no title · QR code, one headline, **Find my phone**.
**Mac — Nearby:** light blue to every edge · mark and one headline · a row per phone with **Pair**, no device ids · no footer.
**Mac — Code sheet:** title names the phone · the code large and monospaced, 3+3 grouping · one state line under it, no raw error codes · **Cancel** always reachable (except while pairing finishes) · no input fields, no OK/submit button.
**Mac — Deck (phone):** toolbar: one group packed at the left (traffic lights, the status pill — green dot alone when
connected, plus lock while locked and the battery glyph + % — then the phone's own name (not the model)), one at the
right (**Phone**, the Settings `gearshape` opening Settings, ⌘,, then the search field with caret) · nothing between
the groups ·
at most four notifications and four photos, then one line of icons · no scroll bar · the list of apps only when asked for, at most one line in the ink · while an agent owns a window or a hand-over waits, an **Agents** section above the page (one glass row per window: icon, name, where it is, **Show** · **Keep** · **Close**, or **Show** · **Done** · **Close** for "Waiting for you"), and none otherwise · offline/reconnecting: dimmed apps, the mark in the middle, banner only when action is needed · one line per launch target: a package with two launcher activities is two lines, each keyed by its activity, and one with no label falls back to the package's last part (a repeated key draws nothing).
**Mac — Banner:** one line, one trailing button at most, never a reason code.
**Mac — App window:** three styles (View ▸ Window Style, ⌥⌘F cycles them; remembered per app package; no stored choice, or one this build does not know, = Framed): **Framed** (default) = the stream inside a 38/5 pt frame (a 21 pt window radius, a 12 pt picture radius, a 0.5 pt hairline, a 1 pt rim, a 10 pt top highlight, the system material, the app's name and the phone's in the system label colour, our traffic lights and controls); **Compact** = a standard window: the stream under AppKit's own opaque title bar, the system's title "<App> (<phone>)" (the phone's name alone in the Phone Mirror) and lights, our controls in its trailing accessory (Phone Mirror: Back · Home · Recents and Live Text); **Immersive** = the stream alone, the lights and controls in a clear-glass pill that fades in after a rest in the top-left hot zone; switching grows or shrinks the window by the difference, the stream keeps its place; full screen looks the same in every style — the stream fills the screen and the window's own native title bar comes down with the menu bar; · the **disconnection overlay** above over the whole window while the picture is stalled or the link is down.
**Mac — Settings:** one source list (Phones first, then General · Input · AI agents; no tabs) · the chosen page is the detail · General ends with what this copy can do · Forget is red and last.
**Mac — Menu bar:** status line first · items in the order listed · icon changes with connection state.
**Android — First run:** one colour, one headline and one main button per page · **Later** on every page but the first · the list ticks itself · no page before pairing asks for a permission.
**Android — Home:** one flat colour per state, the same in light and dark · mark, one headline, at most one button · three switch tiles, a shape on and a circle off · Pause asks for how long · the chip opens Your Computers · bar icons readable on every colour · no FAB · content not under status/nav bars.
**Android — Pairing prompt:** heads-up notification with code + Allow/Deny · in-app card with each digit in its shape, grouped 3+3.
**Copy (all):** sentence case · no "virtual display/stream/HMAC/port" outside diagnostics · max one helper line per element.
