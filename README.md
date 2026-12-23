<p align="center"><img src="docs/icon.png" width="128" alt="ClaudeBar icon"></p>

# ClaudeBar

**Live insights and controls for your Claude Code sessions, right on the MacBook Touch Bar.**

If you run several Claude Code sessions across Terminal or [Rex](https://www.superlogical.com/rex) tabs and windows, ClaudeBar shows you at a glance which ones are working, which ones need you, and how much of your usage is left. Each control is one tap. It appears only while the tab in front is running Claude or Codex; every other tab keeps the app's normal Touch Bar.

<p align="center"><img src="docs/touchbar.png" alt="ClaudeBar on the Touch Bar: usage gauge, attention badge, session chips, and controls" width="100%"></p>

## Features

**Insights**
- **Every session, every tab and window.** One chip per running Claude session, with your current tab first. Swipe to scroll.
- **What each one is doing right now.** For example `1:42 Bash · npm test · 2 agents`, `approve Edit: README.md`, `done 3m · cache 52m` or `idle 1h00 · cache cold`.
- **Status at a glance.**
  - Center mark: spinner = working, pulsing orange = needs you, green check = finished but you haven't looked yet, grey dot = idle.
  - Ring around it: context used (green < 50%, yellow 50–79%, red 80%+).
- **Usage gauge.**
  - 5-hour and 7-day plan usage, each with its reset time.
  - A white tick on each bar marks where an even pace would be.
  - A red `cap 57m` appears when your current pace would hit the limit before the reset.
- **Attention badge.** The number of other sessions waiting on you or finished unseen. Tap it to jump to the next one.
- **Details page.** Tap your current chip, or hold any chip.
  - Shows: title, model + effort, context %, prompt-cache time left, mode, turn time + tokens, running subagents, lines changed, API time, approximate cost, last prompt, folder.
  - Buttons: copy resume command, open folder, go to tab.

**Codex (read-only)**
- [Codex CLI](https://github.com/openai/codex) sessions get chips too, marked `›_`: working / needs you / done, current command and context ring. Tap to jump, hold for details (model, context, last prompt).
- While a Codex tab is in front, the usage gauge shows Codex's 5h/7d limits (when your plan reports them).
- A chip appears after the first message. Allow/Deny, Stop, mode and commands are Claude-only for now.
- Tabs are matched by title, so keep `thread-name` and `activity` in Codex's terminal title (both are on by default).

**Controls** (they only act on the session in the front tab, after checking it's really that tab)

<p align="center"><img src="docs/touchbar-approve.png" alt="ClaudeBar when the session in front asks for approval: Allow and Deny buttons" width="100%"></p>

- **Jump**: tap any chip to switch to that session's window and tab. In Rex, jumping to another Rex session needs **Settings → General → Remote Control** on.
- **Allow / Deny**: appear when the session on screen asks for tool approval.
- **Stop**: interrupts a running turn (needs two taps). Shows as **Esc** when a menu is open, and is hidden when idle.
- **Mode**: shows the live permission mode (manual / accept edits / plan / auto / bypass); tap to cycle, like Shift+Tab.
- **⌘ commands**: /compact /context /usage /model /rename /clear /resume /rewind /exit. Typed into the input for you; you press Return.
- **＋ new**: Claude in a new tab in the same folder, or `--continue`, `--resume`, **Fork this**, or a new window.
- **Hide** (this tab, until you leave the terminal app) and **Quit bar** (two taps).
- **Project logos**: if `~/.config/projects/projects.json` gives a session's folder a logo, its chip shows it (the same file Rex tab logos use).

**Auto-start**: a Claude Code `SessionStart` hook opens ClaudeBar in the background whenever a Claude session starts.

## Requirements

- A MacBook Pro with a Touch Bar (Apple Silicon or Intel)
- macOS 13 Ventura or newer
- [Claude Code](https://claude.com/claude-code) running in **Terminal.app** or **Rex** (iTerm, Ghostty and others aren't supported)

## Install

### Download (easiest)

1. Download **[ClaudeBar.zip](https://github.com/iryansa/claudebar/releases/latest/download/ClaudeBar.zip)** from the [latest release](https://github.com/iryansa/claudebar/releases/latest), unzip it, and move `ClaudeBar.app` to Applications.
2. Open it. The app isn't signed with an Apple Developer ID, so macOS blocks it the first time. Then either:
   - Go to System Settings → Privacy & Security and click **Open Anyway**, or
   - Run `xattr -dr com.apple.quarantine /Applications/ClaudeBar.app`
3. Continue with **First run** below.

### Build from source

```sh
git clone https://github.com/iryansa/claudebar.git && cd claudebar
./build.sh            # needs Xcode Command Line Tools: xcode-select --install
```

This builds `~/Applications/ClaudeBar.app` and starts it. `build.sh` signs it with a local certificate (`ClaudeBar Local Signing`, created once in your login keychain), so macOS remembers its permissions across rebuilds.

## First run

1. **Set up**: ClaudeBar offers to connect to Claude Code. This does two things in `~/.claude/settings.json`, and backs it up first to `settings.json.claudebar-backup`:
   - It wraps your statusline command, so ClaudeBar gets usage and context data. Your statusline still shows exactly as before.
   - It adds the `SessionStart` hook for auto-start.
2. **Permissions**: allow the two prompts.
   - **Accessibility** (called **Device Control and Data Access** on macOS 27+), so its buttons can press keys in your terminal.
   - **Automation → Terminal**, to find your Claude tabs and switch to them (Terminal only; Rex needs no prompt).
3. Click a Terminal or Rex tab where Claude is running, and the Touch Bar switches to ClaudeBar.

## Privacy and how it works

ClaudeBar makes no network calls. It only reads what Claude Code and Codex already write, plus your terminal tabs:

- `~/.claude/sessions/<pid>.json`: each session's name, folder and status (`busy` / `idle` / `waiting`, plus what it's waiting for)
- `~/.claude/touchbar/sl/<sessionId>.json`: a copy of the statusline JSON (context, usage, model, cost, cache), saved by the statusline wrapper. Old files are pruned after 3 days
- The last 256 KB of each session's transcript, read only when it grows (current tool, subagents, title, last prompt)
- Codex: which session files (`~/.codex/sessions/…/rollout-*.jsonl`) running `codex` processes have open, the first line (id and folder) and last 256 KB of each, session names from `session_index.jsonl`, and the titles of Codex tabs
- Terminal tabs via AppleScript: which tab is in front, each tab's tty (matched to each session's process), and the front tab's visible text to read the live mode
- Rex tabs via the `rex` command that comes with Rex: the same three things, plus focusing a tab when you jump to it and opening a new tab

Controls send keystrokes only to the front tab, and only after checking that its tty belongs to the session you tapped.

## Uninstall

1. ⌘ page → **Quit bar** (tap twice), then delete `ClaudeBar.app`.
2. Restore `~/.claude/settings.json.claudebar-backup` over `~/.claude/settings.json`. Or set `statusLine.command` back to the contents of `~/.claude/touchbar/original-statusline` and remove the `SessionStart` hook that mentions `local.claudebar` (via `/hooks`).
3. Delete `~/.claude/touchbar`.

## Development

- `./build.sh`: build into `~/Applications` and (re)start
- `./build.sh login`: also start at login (LaunchAgent, restarts it if it crashes)
- `./build.sh dist`: universal zip for sharing (`dist/ClaudeBar.zip`, with `How to install.txt` from INSTALL.txt)
- `./build.sh remove`: stop it and remove the app and the LaunchAgent
- Icon: `icon.swift` draws it; delete `AppIcon.icns` and rebuild to regenerate
- README images: `./build.sh screenshot` redraws `docs/touchbar*.png` with the app's own views and demo sessions
- Debug log: `open --env CLAUDEBAR_DEBUG=1 --stdout /tmp/cb.log ~/Applications/ClaudeBar.app`
- If you upgraded from an old ad-hoc build and get repeated permission prompts: `tccutil reset Accessibility local.claudebar && tccutil reset AppleEvents local.claudebar`, then allow again.

It uses a private macOS API (`presentSystemModalTouchBar`) to show a Touch Bar while another app (Terminal) is in front, the same approach tools like BetterTouchTool and MTMR use.

## License

[MIT](LICENSE) © 2026 Siddique Ahmad Ryan
