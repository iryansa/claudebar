# ClaudeBar

Touch Bar for Claude Code sessions in Terminal.app. It shows only while the front tab runs Claude; any other tab keeps Terminal's normal Touch Bar.

Needs a Touch Bar MacBook Pro, macOS 13+, Terminal.app and Claude Code. Reads only files Claude Code already writes under `~/.claude`; no network access.

## Install from source

```sh
git clone https://github.com/iryansa/claudebar.git && cd claudebar
./build.sh            # needs Xcode Command Line Tools (xcode-select --install)
```

On first launch it asks to set up usage data, then macOS asks for Accessibility and Automation → Terminal. Click a Terminal tab running Claude and the Touch Bar switches over. See INSTALL.txt for the prebuilt-zip steps and how to uninstall.

## Auto-start

A Claude Code `SessionStart` hook opens ClaudeBar in the background whenever a Claude session starts (the first-run setup adds it):

```json
"hooks": { "SessionStart": [ { "hooks": [ { "type": "command", "timeout": 10,
  "command": "pgrep -xq ClaudeBar || open -g -b local.claudebar >/dev/null 2>&1 || true" } ] } ] }
```

## Build / run

- `./build.sh` builds `~/Applications/ClaudeBar.app` and starts it
- `./build.sh login` does the same and starts it at login (LaunchAgent, restarts if it crashes)
- `./build.sh dist` builds `dist/ClaudeBar.zip` for friends: universal (Apple Silicon + Intel), macOS 13+, with `How to install.txt` (from INSTALL.txt). On first launch it offers to set up the statusline data for them (it wraps their statusline and backs up settings.json)
- `./build.sh remove` stops it and removes the app and LaunchAgent
- Icon: `icon.swift` draws it; delete `AppIcon.icns` and rebuild to regenerate
- Debug: `open --env CLAUDEBAR_DEBUG=1 --stdout /tmp/cb.log ~/Applications/ClaudeBar.app` prints what it detects every 0.5 s

Permissions (one-time): **Accessibility** (called **Device Control and Data Access** on macOS 27+; sends keys) and **Automation → Terminal** (reads and switches tabs). `build.sh` signs the app with a local certificate (`ClaudeBar Local Signing`, created once in your login keychain), so these permissions survive rebuilds. If you're upgrading from an older ad-hoc build and get repeated prompts, clear the stale entries once with `tccutil reset Accessibility local.claudebar && tccutil reset AppleEvents local.claudebar`, then allow again.

## What it shows

- **Usage gauge:** 5h and 7d % used, a white tick for an even pace, the reset time, or a red `cap 1h49` when the current pace hits 100 % before the reset
- **🔔 badge:** number of other sessions waiting on you (orange) or finished but not looked at (green). Tap it, or the gauge, to jump to the next one
- **Session chips** (swipe to scroll; your current tab comes first):
  - The ring is context % used: it fills clockwise, green < 50, yellow 50–79, red 80+ (empty = no statusline data yet). The center mark is the status: spinner = busy, pulsing orange = waiting, green check = finished but not seen yet, grey dot = idle
  - The second line shows what it's doing: `3:12 Bash · git status · 2 agents`, `approve Bash: git push`, `done 4m · cache 52m`, `idle 1h00 · cache cold`
  - Tap = jump to that window and tab. Tap your current chip (or hold any chip) = details

## Controls (front session only; nothing fires unless the front tab is that session)

- **Allow / Deny:** shown instead of the other controls when the session on screen asks to `approve <tool>` (they send `1` / Esc)
- **Stop / Esc:** sends Esc. Shows as **Stop** while Claude is working (needs a second tap, "again?"), as **Esc** while a menu or dialog is open (e.g. after /model), and is hidden when idle
- **Mode pill:** shows the current permission mode, read live from the footer Claude draws on screen (the transcript only records it when a message is sent) (purple auto, teal plan, indigo accept edits, red bypass, grey manual); tap = Shift+Tab to cycle
- **⌘:** /compact /context /usage /model /rename /clear /resume /rewind /exit. Each is typed into the input without Return, so you press Return yourself. Also **Hide** (hides the bar for this tab until you leave Terminal) and **⏻ Quit bar** (quits ClaudeBar itself, not Claude; needs a second tap; reopen it from Applications)
- **＋:** new tab in the same window and cwd with `claude`, `--continue`, `--resume`, **Fork this** (`--resume <id> --fork-session`), or a new window
- **Details page:** title, AI title, model + effort, ctx % of window, prompt-cache warm time, mode, turn time + tokens, running agents, lines +/−, API time, ≈cost, last prompt, cwd; plus **Resume cmd** (copies `cd … && claude --resume <id>`), **Open folder**, **Go to tab**

## Data sources (all reads)

- `~/.claude/sessions/<pid>.json`: name, cwd, status (`busy` / `idle` / `waiting` + `waitingFor`)
- `~/.claude/touchbar/sl/<sessionId>.json`: copy of the statusline JSON. The first-run setup sets your statusline command to `~/.claude/touchbar/statusline-tee.sh`, which saves it and then runs your original statusline (backup: `settings.json.claudebar-backup`). You can instead add the same save step to your own statusline script. Old files are pruned after 3 days
- The last 256 KB of each session transcript, read only when it grows
- The pid's controlling tty, matched to Terminal tabs via AppleScript
