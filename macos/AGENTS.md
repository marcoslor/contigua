# Mac code

- Never run a Contigua Mac binary without `--profile <name>`: it would rewrite the person's profile.
- Never install skills or packages at run time.
- Write code that would pass Swift 6 strict concurrency, but don't switch the language mode.
- **Menus:** only SwiftUI `commands`. AppKit items inserted into a SwiftUI menu get dropped. A disabled menu item eats its key, so phone keys in stream windows (⌘F) are window-scoped.
- **Layout:** size from the proposal at layout time. Never debounce or store a width in state.
- **Stream picture:** the encoder pads sizes; show only the content rect the phone reports. Prove picture bugs on the emulator with decoded frames, not only the fake phone.
- `Session.onVideoEvent` calls back on the session queue. Hop to main before touching window or controller state.
