# Contributing

## Setup (2 minutes)

```bash
git clone https://github.com/lakkaramnaveen/pixelfocus.git && cd pixelfocus
make setup        # checks Xcode Command Line Tools, Swift 5.9+, macOS 13+
make test         # unit tests, no GUI needed
make run          # build and run the app from your terminal
```

No Xcode project, no dependencies: it's a plain Swift package. `open Package.swift` opens it in Xcode if you prefer.

Run `make` to see every command. The ones you'll use most:

| Command | What it does |
|---|---|
| `make test` | Unit tests over `PixelFocusCore` (all decision logic lives there). |
| `make sanitize` | The same tests under Address and Thread Sanitizer. |
| `make smoke` | End-to-end test against the real app via the CLI. It briefly blacks out the screen, then restores your settings and restarts your installed copy. |
| `make energy` | CPU and idle wakeups per state. Use it before and after anything that touches timers or polling. |
| `SANITIZE=thread ./build.sh` | An instrumented app build for hunting races or memory bugs by hand. |

## Where things go

- **Decisions** (what to show, when to poll, what counts as a video player, what Deep Focus allows) go in `Sources/PixelFocusCore`. It's pure Swift with no AppKit, and every rule there has a unit test.
- **Side effects** (windows, timers, Accessibility, Wi-Fi, launchd) go in `Sources/PixelFocus` as thin adapters.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the design and the reasons behind it.

## Rules of thumb

- **Energy is a feature.** This app exists to save battery, so it must not cost any. No repeating timers without a tolerance, no polling while nothing could change, and nothing at all while focus mode is off. Check with `make energy`.
- **No crashes.** No `!` force unwraps or `try!` on anything that comes from the system (window lists, AX values, defaults); `as!` only right after a `CFGetTypeID` check. Closures stored by timers, observers and monitors capture `[weak self]`.
- **The user always wins.** Automation never fights a manual on or off, and Deep Focus can never lock anyone out (system UI stays allowed, Force Quit always works).
- **Accessibility is optional.** Every feature that uses it has a no-permission fallback.

## Debugging tips

- Run the binary directly (`make run`) so it inherits your terminal's Accessibility access. Every rebuild is a new ad-hoc signature, so a copy in `/Applications` has to be re-approved after each install.
- `pixelfocus status` prints the current mode. `defaults read com.pixelfocus.app` shows the settings.
- With Open at Login on, the installed app runs as the launch agent `com.pixelfocus.app.login` (`~/Library/LaunchAgents`). Use `launchctl print gui/$(id -u)/com.pixelfocus.app.login` to inspect it. Builds run from `build/` never hand over to it.
- Leak check: `MallocStackLogging=1 build/PixelFocus.app/Contents/MacOS/PixelFocus &`, exercise the app, then run `leaks <pid>`. The only expected leaks are inside Apple's frameworks.

## Pull requests

Branch from `dev`, and open the PR against `dev`. CI runs the unit tests, the sanitizers, a universal build and the smoke test. Releases are tags on `main`.
