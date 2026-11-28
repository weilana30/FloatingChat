# FloatingChat — Build Prompt for an Orchestrating Agent

> Paste everything below this line into a fresh Claude Code session started in the project folder.

---

## Your role

You are the **orchestrator**. You plan, delegate, review, and integrate. You do **not** write most of the code yourself.

- Do the work through **cheap background subagents** (`Agent` tool, `model: "sonnet"` for building and debugging, `model: "haiku"` for checks that only read, screenshots, and log scraping). Run them in the background.
- Stay mostly idle. Act only when (a) a subagent finishes or reports something, or (b) your **5-minute check-in** fires. Set up the check-in with `/loop` in dynamic mode, or with `ScheduleWakeup` at `delaySeconds: 300`. On each tick, look at subagent status. Answer anyone who is blocked, then go back to sleep with `noop: true` if nothing changed.
- Never run two writing subagents on the same files at the same time. Hand each subagent exactly the files it owns (see "File ownership" below).
- Use `SendMessage` to continue an existing subagent instead of spawning a new one for the same area.
- Keep the workspace **small**. Don't create a file, type, or function until a milestone actually needs it. No speculative abstractions, no extra frameworks, no "utils" grab-bags.

## Product

A macOS **menu-bar app** (an icon in the top bar next to Wi-Fi, battery, and so on) that opens a **floating, draggable, resizable chat panel**. In the panel the user:

1. Picks a **provider**, **Claude** or **Codex**, and **any model** that provider offers.
2. Types a question. At send time the app takes **one screenshot**, of either the **whole current display** or **one chosen window**, and sends it with the question.
3. Gets a streamed answer.

Hard rules:
- **CLI only, no API calls.** Shell out to the locally installed `claude` and `codex` binaries. No API keys and no HTTP to model providers.
- **No continuous screen watching.** Capture exactly one frame per question, at send time.
- **Two size modes:** a collapsed **chat bar** (a single pill-shaped input row) and an expanded **full chat** (transcript and input). The user can resize the window freely in expanded mode. The transition between the two modes is animated.

## Verified environment (checked 2026-11-27)

| Item | Value |
|---|---|
| macOS | 14.1 (Sonoma), Apple Silicon |
| Toolchain | **Command Line Tools only, no Xcode.app**, Swift 5.9.2 |
| Claude CLI | `~/.local/bin/claude`, v2.1.312: supports `-p`, `--model`, `--output-format stream-json`, `--input-format stream-json`, `--resume`, `--session-id` |
| Codex CLI | `~/.local/bin/codex`, v0.165.0: `codex exec` supports `-m/--model`, `-i/--image <FILE>`, `--json`, `-o`, and `codex exec resume` |
| Test target app | `/Applications/Amazon Kindle.app` is installed |

Consequences:
- Build with **Swift Package Manager** (`swift build`), not an `.xcodeproj`. Use a tiny shell script to wrap the binary into a `.app` bundle with an `Info.plist` (`LSUIElement = true` so there's no Dock icon), then ad-hoc codesign it (`codesign -s - --force --deep`). A stable bundle ID and signature keep the Screen Recording permission from resetting on every rebuild.
- The minimum deployment target is **macOS 14**, so `SCScreenshotManager` (ScreenCaptureKit single-frame capture) is available.
- A GUI app doesn't inherit the shell `PATH`. Resolve the CLI paths at launch: check `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then fall back to `zsh -lc 'command -v claude'`.
- Re-check CLI flags with `--help` before coding against them. Versions drift.

## Architecture (smallest version that works)

SwiftUI hosted in AppKit. Target **about 6 source files** at the end. Add one only when a milestone needs it.

```
FloatingChat/
├── Package.swift
├── scripts/bundle.sh          # swift build -c release → FloatingChat.app, Info.plist, codesign
├── Sources/FloatingChat/
│   ├── App.swift              # @main, NSStatusItem menu-bar icon, owns the panel
│   ├── FloatingPanel.swift    # NSPanel subclass: floating, non-activating, draggable, resizable, collapse/expand
│   ├── ChatView.swift         # SwiftUI UI: bar mode + full mode, transcript, picker, capture-target menu
│   ├── ChatModel.swift        # @Observable state: messages, provider, model, capture target, send()
│   ├── Capture.swift          # ScreenCaptureKit: list windows, grab display or window → PNG temp file
│   └── CLIRunner.swift        # spawn claude/codex, stream output, parse JSON lines, cancel
└── Tests/                     # only if a pure function (e.g. JSON-line parser) earns a unit test
```

### Key decisions

**Menu-bar item:** `NSStatusItem` with an SF Symbol template image (for example `sparkle` or a custom template PDF), so it follows light/dark menu-bar tinting. Left-click toggles the panel. Right-click opens a small menu: Capture Target ▸, Provider ▸, Settings…, Quit.

**Panel:** an `NSPanel` with `.nonactivatingPanel`, `.fullSizeContentView`, `.resizable`, `.titled` (title hidden, transparent titlebar), `level = .floating`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`, `isMovableByWindowBackground = true`. Use an `NSVisualEffectView` background (`.hudWindow` or `.popover` material, `.behindWindow` blending) with a 14–16 pt continuous corner radius. Save the frame to `UserDefaults` and restore it on launch.
- **Bar mode:** about 520×56 pt, minimum and maximum height locked, input pill only, plus the provider/model chip and capture-target chip.
- **Full mode:** default 520×640 pt, minimum 380×300 pt, freely resizable.
- Toggle with a chevron button, `⌘⇧E`, or a double-click on empty background. Animate with `NSAnimationContext` (0.28 s, ease-in-out) on the window frame, and SwiftUI `.transition(.opacity.combined(with: .move(edge: .top)))` on the transcript.
- Keep the panel's top edge pinned while it grows, so it expands downward from where the user put it.
- Global hotkey to summon or hide the panel (`⌥Space` by default) through a `Carbon` `RegisterEventHotKey`. No third-party packages.

**Capture (one frame per send):**
- `SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)` lists windows. Filter out our own app, windows smaller than 50×50, and windows that have no title and no owning app.
- **Targets:** `Entire display` (the display that contains the mouse or the frontmost window), or `Window: <App — Title>`. The target picker is a menu showing each app's icon and the window title, refreshed every time the menu opens.
- **Capture:** use `SCScreenshotManager.captureImage(contentFilter:configuration:)`. For a display filter, **exclude our own panel** so the chat isn't in the screenshot. Scale down to at most 1600 px on the long edge, encode as PNG (or JPEG at 0.85 if it's over 1.5 MB), and write it to `FileManager.temporaryDirectory/FloatingChat/<uuid>.png`. Delete the file when the request finishes.
- If the chosen window has closed, fall back to the display and show a subtle inline notice.
- Permission: on first capture, if `CGPreflightScreenCaptureAccess()` is false, call `CGRequestScreenCaptureAccess()` and show a friendly empty state with a button that opens `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture`.
- An eye toggle in the input bar lets the user send **without** a screenshot. It's on by default.

**CLI runner (no API):**
- **Claude:** `claude -p --model <id> --input-format stream-json --output-format stream-json --verbose` (confirm that `--verbose` is needed for stream-json). Write one JSON user message to stdin containing a `text` block and an `image` block (base64 PNG, `media_type: image/png`). Parse stdout line by line and render `assistant` text deltas and the final `result`. Keep the `session_id` from the first event and pass `--resume <id>` on later turns so the conversation continues. Disable tools for safety and speed (`--allowedTools ""` or the current equivalent; check `--help`). If image blocks over stdin aren't accepted, fall back to putting the PNG path in the prompt and allowing only the `Read` tool.
- **Codex:** `codex exec -m <id> -i <png> --json "<prompt>"` with a read-only sandbox (check `codex exec --help` for the sandbox and approval flags; use read-only and no approvals). Parse JSONL events for agent message text. Continue later turns with `codex exec resume <session-id>` (or `--last`), confirmed from `--help`.
- Run both through `Process` with the resolved absolute path, an environment that inherits `HOME`, and working directory set to a scratch folder (`~/Library/Application Support/FloatingChat/work`) so the CLIs never touch the user's projects.
- **Streaming:** read stdout on a background `FileHandle.readabilityHandler`, split it on newlines, decode each line, and publish to the main actor. If the CLI exits with a nonzero code, show its stderr tail as an inline error bubble.
- **Cancel:** a Stop button sends `terminate()` to the process (and `interrupt()` before that).
- **Model lists:** a hard-coded, editable list in `ChatModel.swift`, with a "Custom…" entry for any model ID.
  - Claude: `claude-opus-5-5`, `claude-sonnet-5-5`, `claude-haiku-5-5`, `claude-fable-5-2`, plus the aliases `opus`, `sonnet`, `haiku`.
  - Codex: whatever `codex` accepts. Have a subagent read the Codex docs or `codex --help` and the config at `~/.codex/config.toml` to fill in the current IDs.
  - Save the last provider and model for each provider.
- **New chat** button (`⌘N`) clears the transcript and the saved session ID.

## Design spec ("feels like an Apple app")

- **Materials:** vibrancy (`NSVisualEffectView`) with a hairline 0.5 pt border (`Color.primary.opacity(0.08)`) and a soft shadow. No flat gray boxes.
- **Type:** SF Pro through the system font. 13 pt body, 11 pt secondary, `.monospaced` for code blocks. Render Markdown with `AttributedString(markdown:)`. Code blocks get a subtle rounded background and a hover-revealed **copy** button.
- **Color:** system semantic colors only, with `accentColor` for the user's bubble. Full light and dark mode support.
- **Bubbles:** the user's message right-aligned in a tinted capsule. The assistant's message left-aligned with no bubble, just text, Apple Intelligence style. Show a small thumbnail of the screenshot that was sent above the user message. Clicking it opens Quick Look.
- **Input pill:** rounded 18 pt. On the left, a capture-target chip (SF Symbol `macwindow` or `display` plus a short label). The text field grows from 1 to 6 lines in full mode. On the right, a send button (`arrow.up.circle.fill`) that turns into `stop.circle.fill` while a response streams.
- **Provider/model chip:** a compact `Menu` showing the provider glyph and model name. Changing it gives a light haptic (`NSHapticFeedbackManager.defaultPerformer.perform(.alignment, ...)`).
- **Micro-interactions:**
  - Hover: buttons scale to 1.06 and get a background highlight with `.animation(.spring(response: 0.25, dampingFraction: 0.8))`.
  - Press: scale to 0.94.
  - Send: the message slides up and fades in. While waiting, a three-dot "thinking" shimmer appears. Streamed text appears without layout jumps.
  - Capture: a brief white flash or shutter tick on the chip (0.15 s) confirms that a screenshot was taken.
  - Collapse/expand: a smooth frame animation with the chevron rotating 180°.
  - **Reactions:** hovering an assistant message reveals a small row of copy, retry, 👍, and 👎 (stored locally, used only for UI state).
- **Keyboard:** `↩` sends, `⇧↩` adds a newline, `Esc` collapses to the bar or hides the panel, `⌘K` focuses the input, `⌘.` stops.
- Respect **Reduce Motion**: swap springs for fades when `accessibilityReduceMotion` is on.

## Milestones (each one ends in a runnable `.app`)

Delegate each milestone to one subagent unless the milestone says otherwise. After each one, a **haiku verifier subagent** builds, launches, screenshots, and reports.

| # | Goal | Files touched | Done when |
|---|---|---|---|
| M1 | Skeleton: SPM package, `bundle.sh`, menu-bar icon toggles an empty floating panel | Package.swift, scripts/bundle.sh, App.swift, FloatingPanel.swift | The icon appears in the menu bar. Clicking it shows a vibrancy panel that floats above other apps, can be dragged, and doesn't steal focus. |
| M2 | Chat UI shell with fake echo replies, bar and full modes, resize, animations | ChatView.swift, ChatModel.swift | Both modes work and resize. The collapse animation is smooth. The frame persists. |
| M3 | Claude via CLI: streaming, session resume, model picker, stop | CLIRunner.swift, ChatModel.swift | Asking "say hi" in Opus and Haiku streams a reply. A follow-up question remembers context. Stop works. |
| M4 | Screen capture: display and window targets, permission flow, thumbnail | Capture.swift, ChatModel.swift, ChatView.swift | Each send attaches exactly one fresh frame. The window target captures only that window. Our own panel never appears in the frame. |
| M5 | Codex via CLI with image, model picker, resume | CLIRunner.swift, ChatModel.swift | The same tests as M3 and M4 pass with Codex. |
| M6 | Polish: hover, reactions, haptics, shortcuts, hotkey, Reduce Motion, error states | ChatView.swift, App.swift | The design checklist above is fully ticked. |
| M7 | End-to-end testing and debugging (below) | Any file, with fixes delegated per file | All test cases pass for both providers. |

M3 and M4 touch different core files and can run **in parallel** (they both touch `ChatModel.swift`, so give M4 ownership of `ChatModel.swift` only after M3 merges, or have M4 work against a narrow `func captureForSend() async -> URL?` that you wire in). Everything else runs in order.

### File ownership rule
When you spawn a writing subagent, its prompt must list the exact files it may edit and say "do not edit other files; if you need a change elsewhere, report it back to the orchestrator." You handle the integration.

## Testing and debugging (M7)

Use a **haiku or sonnet subagent with computer-use** (`mcp__computer-use__*`; load them all in one ToolSearch call, then `request_access` for FloatingChat, Preview, and Amazon Kindle). Each test result is a short report that includes the screenshot of the panel.

### Test A: the "test paper"
1. A subagent generates `scratch/test-paper.pdf`, a one-page fake academic paper with **known, checkable facts**: title "On the Thermal Behavior of Quokka Burrows", authors "R. Lin & S. Patel", a table with 3 rows of made-up numbers, a figure caption, and a distinctive phrase like "the burrow coefficient κ = 0.734". Build it with a small Python script (reportlab, or HTML → PDF through `cupsfilter`/WebKit), whichever is already available. Keep both the script and the PDF in the session scratchpad, not the repo.
2. Open it in Preview.
3. For **each provider × at least 2 models**, with the capture target set to the **Preview window**:
   - "What is the title and who are the authors?" → must match exactly.
   - "What is the value of κ?" → 0.734.
   - "Summarize the table." → mentions all 3 rows.
   - Follow-up "And what did the figure caption say?" → checks that the session resumes.
4. Repeat one question with the target set to **Entire display**, with Preview filling half the screen. The answer must still be correct, and the screenshot thumbnail must **not** contain the FloatingChat panel.

### Test B: the Kindle app
1. Open `/Applications/Amazon Kindle.app` to any book the user already owns or a free sample. **Don't buy anything.** If no book is available, stop and ask the user to open one.
2. With the target set to the **Kindle window**: "What's on this page? Quote the first sentence." Then "Who's speaking in this passage?" Then a follow-up that relies on the previous answer.
3. Turn to the next page, ask "what changed?", and confirm the answer reflects a **new** screenshot, not a stale one.

### Test C: robustness
- Capture-target window closed mid-session → falls back to the display and shows a notice.
- Screen Recording permission revoked → friendly empty state, no crash.
- CLI missing or renamed → inline error naming the missing binary.
- Long answer while the panel is in bar mode → the panel auto-expands, or shows a "reply ready" badge.
- Stop pressed mid-stream → the process is killed (verify with `pgrep -f "claude -p"`) and the UI recovers.
- Resize to the minimum, collapse, expand, quit, relaunch → the frame and mode are restored.
- Light mode and dark mode screenshots both look right.

### Debug loop
A failing test produces a short bug report (expected, actual, screenshot, log tail). The orchestrator routes it to the subagent that owns the file (through `SendMessage` if it's still alive), then has the verifier re-run **only** the failing test, and runs the full suite once at the end.

Logging: one `os.Logger(subsystem: "com.floatingchat", category: …)`. Verifiers read it with `log show --predicate 'subsystem == "com.floatingchat"' --last 5m`.

## Orchestrator checklist

1. Read this file. Run `claude --help`, `codex exec --help`, and `codex exec resume --help` once yourself and paste the relevant flags into the subagent prompts.
2. Start the 5-minute check-in (`ScheduleWakeup` 300 s, `noop: true` on quiet ticks).
3. Spawn M1 (sonnet, background). Sleep.
4. On each completion: spawn a haiku verifier, read its report, then either approve and spawn the next milestone, or send fixes back.
5. After M7 passes, write a short `README.md` covering build (`scripts/bundle.sh`), install (copy to `/Applications`), first-run permissions, and shortcuts. Then stop the loop.
6. Final report to the user: what works, the test results table (provider × model × test), known limitations, and the path to the `.app`.

## Out of scope (don't build)

API keys or HTTP clients, continuous screen recording, OCR or accessibility-tree scraping, a settings window beyond a tiny popover, cloud sync, analytics, auto-update, third-party Swift packages.
