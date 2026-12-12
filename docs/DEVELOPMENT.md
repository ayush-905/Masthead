# Masthead development notes

This file is for people working on Masthead: how it fits together, the build and test commands, how each feature behaves in detail, what has been checked, and the decisions made while building. To install and use the app, read the [README](../README.md).

## Status (12 Dec 2026)

Version 0.1.0 is the first public release: free, open source (MIT), with a daily look for a newer release. Everything in the original plan is built:
- the week-1 spike
- phase 1 (match the basics)
- phase 2 (Codex and our edges)
- v1.1 (cost, forecast, wrap-up)

Not done: notarisation (it needs an Apple Developer ID, so the app is signed with a self-signed certificate and macOS refuses the first open), installing an update from inside the app, and a website. Phone and Slack approvals stay parked.

## How it fits together

```
Claude Code ─┐                      ┌─▶ notch panel on each screen (card, question, sessions, alerts)
Codex ───────┼─ notch-hook ─socket─▶│   Masthead.app
             │   hooks              ├─▶ activity log + ledger (SQLite)
             │   status line        ├─▶ jump back / typed replies (AppleScript, tmux)
             │   mcp (tools)        └─▶ Touch ID, keep awake, Setup, Settings, Wrap-up
             └─ answers, picks ◀─────────
```

- **`notch-hook`** is one small command inside the app. Claude Code and Codex run it as:
  - **hooks:** `claude-permission`, `claude-event`, `codex-permission`, `codex-event`
  - **a status line:** `statusline`
  - **an MCP server:** `mcp`, offering the tools `notch_progress`, `notch_ask`, `notch_notify` and `notch_task`
- **It talks to the app over a Unix socket** in `~/Library/Application Support/Masthead/`. Only your user can open it, and the app refuses other users. See "Privacy and security" in the [README](../README.md) for what that does and doesn't protect.
- **Only two things wait for you:** permission requests (up to 590 s) and `notch_ask` questions (up to 10 minutes by default). Everything else is passed on and forgotten.
- **If the app isn't running:** every hook prints nothing and exits 0. The tools tell the agent to ask in the chat instead.

## Commands

```bash
scripts/bundle.sh                 # build build/Masthead.app, the app you run (signed with a local certificate, or ad hoc)
scripts/run.sh                    # (re)start it; log in build/masthead.log
scripts/bundle.sh test            # build build/test/Masthead.app, the copy with test hooks that the test scripts drive
swift run masthead-selftest       # 815 core checks (no XCTest without Xcode)
scripts/roundtrip-test.sh         # 166 end-to-end checks on a separate hidden test copy; never touches the running app
scripts/install-sandbox.sh        # ~/masthead-sandbox with the hooks in its own .claude/settings.json
scripts/demo.sh                   # a 2-minute tour of every card and alert, on a separate copy (nothing recorded)
scripts/package.sh                # build/dist/Masthead-<version>.dmg and Masthead-<version>.zip for a release: the app for Apple silicon and Intel; the zip also holds install.sh, INSTALL.txt, the mod
claude plugin test mods/masthead-usage      # the usage mod's 3 tests
claude plugin validate mods                  # the mod and its marketplace
```

### Sharing a build

`scripts/package.sh` packs the app you run twice: as a disk image to drag to Applications, and as a zip with an installer and a page of instructions. The version comes from the `VERSION` file. The build is signed with the local certificate (or ad hoc) and is not notarised by Apple, so macOS won't open a downloaded copy until the person chooses "Open Anyway" in System Settings, or `install.sh` has cleared the download flag; the README and `INSTALL.txt` say so. Notarising needs a Developer ID certificate.

### Two builds

The app you run has no test hooks: it ignores `MASTHEAD_TEST_MODE`, `MASTHEAD_SOCKET` and every other `MASTHEAD_*` override, refuses every `debug-*` command, and answers `status` with counts only. The test scripts need the other build, `scripts/bundle.sh test`: the same optimised code with the hooks compiled in (`-DMASTHEAD_TEST_HOOKS`), kept in `build/test/` so it is never the one your hooks point at. Debug builds (`swift build`, `scripts/bundle.sh debug`) have the hooks too.

### Test-only `notch-hook` commands

They work only in a test copy: the test build, started with `MASTHEAD_TEST_MODE=1`.

| Command | What it does |
| --- | --- |
| `status` | Prints what a test copy is showing. The real app answers only with how many requests, sessions and questions it has, its process id and `testMode=false`. |
| `debug-answer allow\|deny\|always\|deny-notes TEXT\|N` | Answers the waiting card, or picks option N of a question. Test copy only. |
| `debug-answer questions "2\|1,3\|=words"` | Answers a card of Claude's questions: option numbers per question, or `=` and your own words. Test copy only. |
| `debug-expand on\|off` | Opens or closes the notch. |
| `debug-snapshot DIR` | Saves pictures of the notch panels. |
| `debug-window setup\|setup-codex-hooks\|setup-codex-tools\|setup-claude-app\|activity\|settings\|settings-pages\|wrapup DIR` | Saves a picture of a window without taking focus. |
| `debug-window film\|film-pill DIR` | Saves a picture every 30 ms while the notch (or pill) opens and closes. |
| `debug-install-settings FILE` | Runs the installer on a file without a backup; for sandboxes. |
| `debug-drop FILE...` | Puts files in Clips, as if dropped on the notch. |
| `debug-focus start MIN\|pause\|resume\|add\|end\|finish\|open [off]` | The focus timer without clicks; `finish` ends it as if time ran out. |
| `debug-clipboard copy TEXT\|copy-file PATH…\|copy-picture PATH\|copy-marked TYPE TEXT\|copy-from BUNDLEID TEXT\|again N\|press KEY\|pause on/off\|access allowed/ask\|clock SECONDS\|board\|…` | Clipboard history on a test copy's private clipboard (`MASTHEAD_PASTEBOARD`, must start with `dev.masthead.test.`). The real app refuses every verb. |
| `debug-tasks add TEXT\|done TITLE\|snooze TITLE\|remind TITLE\|page NAME\|notes TEXT\|note-to-task OFFSET\|peek SESSION\|prs\|hide PAGE\|show PAGE\|calendar\|media "TITLE\|ARTIST\|playing"\|media press next\|press-allow\|update VERSION\|update by-hand VERSION` | Tasks and notes without clicks, a session's peek, and another look at pull requests. `press-allow` makes the same call as the Allow button and prints `unfolded`, `too soon` or `allowed`. `film-page "PAGE FOLDER"` turns to a page and saves a picture every 16 ms for half a second, to check that the shape never trails its content. A test copy keeps tasks in `MASTHEAD_TASKS_FILE` (never Reminders), notes in `MASTHEAD_NOTES_FILE`, reads events from `MASTHEAD_CALENDAR_FILE` (never your calendars; times may be "+30" minutes from now), edits `MASTHEAD_CLAUDE_APP_CONFIG` instead of the Claude app's config, and reads GitHub's answer from `MASTHEAD_GH_FIXTURE` (never GitHub; `MASTHEAD_GH_ORGS` names the organisations). The real app refuses `page clipboard`. `update VERSION` hands the copy a release as if GitHub had named it (a test copy never asks GitHub) and prints `newer VERSION` or `not newer`; `by-hand` is the menu's own look, which always answers. |

A test copy with `MASTHEAD_TEST_PANELS=1` also draws its panels, for pictures of cards.

## Feature notes

The [README](../README.md) has the short version of what the app does. These are the full notes: the exact limits, timings and where each thing is read from.

### Approvals

- **The card** shows the command or file, a risk label, a red and green diff for edits (long lines wrap, up to 4 rows), and Deny, Always and Allow. Keys: ⌘A, ⌘N, ⌥A.
- **Nothing is allowed unseen.** The card shows the first 6 rows of a command, 14 lines of a diff, 16 of a plan and 3 rows of each input line. When a request is longer, the card says "Part of this request is not shown" and the Allow button (and ⌘A, ⌃⌥A) reads **Show all**: the first press unfolds the card into boxes that scroll, and only a later press allows. Characters that draw nothing or turn text around are spelled out (`⟨U+202E⟩`). Links in an agent's plan or reply are shown as plain words and can't be clicked.
- **From any app:** ⌃⌥A allows and ⌃⌥D denies the request on show, without opening the notch (plans: approve and send back). The two keys exist only while a request waits, never answer a question card, and Allow still asks for Touch ID where the card would. Settings → Approvals turns them off.
- **A moment to read:** Allow (button or key) does nothing in the first 0.8 seconds after a card comes on show or is unfolded. The time counts from when the card became the one on show, not from when the request arrived, so a second press meant for one request never answers the next.
- **Deny with a note:** type what the agent should do instead in the line under the request, then Deny (or ↩). The agent gets your words instead of the plain denial.
- **Always saves one narrow rule**, never a mode switch or a blanket rule:
  - Claude Code: one of Claude Code's own allow rules, such as `Bash(git push:*)` or one MCP tool.
  - Codex can't save rules from a hook, so Masthead keeps its own list (Settings): one or two leading words, nothing chained, never risky. Matching Codex requests are answered without a card.
    - Nothing may follow the command: no `&&`, `;`, `|`, redirects, `$(…)`, backticks, and no single `&` either.
    - No rule for anything that runs what it is handed: `env`, `xargs`, `find`, `sudo`, `ssh`, `eval`, `open`, `defaults`. A shell or an interpreter can have a rule for one script (`python3 build.py`), never for itself (`python3 -c …`, `bash -c …`).
    - A one-word rule only for programs that read and list (`ls`, `cat`); never `rm`, `mv`, `curl` and the like.
    - Rules saved by an earlier version that break these no longer match anything.
- **Touch ID**, or the Mac password, before Allow on risky requests and on any request containing one of your phrases (Settings). On by default.
- **The risk label is a hint, not a guarantee.** It reads through quotes and backslashes (`\rm`), into `sh -c`, `eval`, `xargs`, `find -exec`, `sudo` and inline code (`python3 -c`, `node -e`, `osascript -e`), resolves `..` in paths, and reads commands sent as a list of words or under another tool's name. It can still be fooled. A request with no label is not a safe request: read it.
- **Plans** (Claude Code's plan mode) show as a plan card: Approve, or Send back with notes that go to Claude.
- **Claude's own questions** (AskUserQuestion) show as a question card: the options with their descriptions, pick-any checkboxes, several questions as tabs, your own typed answer, Send. Keys 1–9, ↩, Tab. The answers go back with Allow, filled into the tool's input the way Claude's own prompt does; "Answer in Claude app" leaves it to the app instead. Works in Claude desktop sessions (checked live 5 Dec).
- **Answered somewhere else:** a card answered in the Claude app or the terminal leaves the notch within a second. Masthead reads the session's transcript for that request's result; the hook then prints nothing. A session that stops takes its cards along.
- **Other tools** read as lines (message, title, query…), not raw JSON; MCP tools are named "server · tool". The jump button names the app: Claude app, Terminal, iTerm2, Cursor…

### Agents talking to you (MCP tools)

- `notch_progress` puts a status line and a progress bar on the agent's session row.
- `notch_ask` shows a question with 2 to 6 options; the agent waits for your pick. Keys 1–6.
- `notch_notify` shows a short note with a sound.

### Sessions

- **The list:** hover over the notch or press **⌃⌥N**. Each row shows the session's name, status, agent (a Codex badge), model, Claude Code's cost estimate and progress. A Claude desktop app session is named as in the app's sidebar, read from the app's own file for it; other sessions show their project folder. One desktop session keeps one row, even when the app restarts Claude Code for it under a new id. Click a row to jump back: to its terminal tab, or, for a Claude desktop app session, to that exact session (through the app's `claude://code/continue?session=local_…` link).
- **Reply:** in Terminal, iTerm2 and tmux sessions, the reply button types a line into the session. The Claude desktop app can't be typed into.
- **Alerts:** finished, failed, waiting, needs you, a usage limit at 90%, stuck (the same command failed three times), and agents' notes. Alerts stay quiet only for the session you're looking at: for the desktop app, the session it has in view, not the whole app.
- **A long list scrolls:** six rows show; "↑ 2 earlier" and "↓ 3 more" (a click, the scroll wheel, or ↑↓) reach the rest. Sessions waiting for you sort above those working.
- **Recent alerts:** every alert stays in a list under the sessions after its few seconds on screen (the latest 20, for 8 hours, in memory only). New ones open the list by themselves with "3 new"; once the open notch has shown them it folds to one line. A click goes to the session or the pull request; alerts held during a focus session are listed too.
- **Keep awake:** the Mac doesn't idle-sleep while an agent works (Settings).

### Today (the first page; hover opens on it)

- **Three coloured cards side by side:** Sessions (the four that matter most; a click jumps to one, the title opens the Sessions page), Tasks (the next four, with a circle to finish one) and Focus (start 25, 45 or 60 minutes, or Pause, +5 min and End while it runs). Usage bars and recent alerts sit underneath. This page is wider (640 points).
- **Each section has its own colour:** sessions blue, tasks green, notes amber, clipboard pink, pull requests teal, focus purple. The header tabs are icons in those colours; the page you're on also shows its name. ⌘1–8 switch pages (fewer when some are hidden).
- **Hide pages you don't use:** Settings → Notch pages. A hidden page leaves the rail, ⌘1, ⌘2… count only the pages left, and hiding Sessions or Tasks also takes its card off Today. The last page can't be hidden. ⌃⌥V still opens clipboard history and pull request alerts still come; they have their own switches.

### The closed notch

- **One dot per session** (up to 5, then "+N"): orange needs you, yellow waiting for you, blue working, green finished, red failed, grey idle. Sessions that need you come first.
- **Usage beside them:** "5h 62%" and, in the pill, "7d 38%": green under 60, amber to 89, red from 90. An orange number shows how many requests wait. Idle, the pill is just the binoculars.

### What the agent did

- **Live steps:** a peek lists the last five things the agent did under "Now" ("Read handler.ts", "Edited retry.ts +5 −2", "Ran the webhook tests"), with the running one marked. A working session with no plan shows its latest step on its row.
- **Honest finish:** a finished alert and row start with what changed since your last prompt: "2 files changed · tests pass", "tests failed", "tests not run", or "tests passed before the last edit" when edits came after the last test run. Read from the session's transcript; Claude sessions only.
- **Collision warning:** when two sessions change the same file within 10 minutes, an alert names the file and both sessions. A request to edit such a file says "“api” changed this file 2 min ago", and a git command that discards work (reset --hard, checkout ., clean, stash, rebase, force push) warns when another session is working in the same folder. A warning only: nothing is blocked.

### Session peek

- **Click a session** in the notch (or press space on the highlighted one) to see its plan and Claude's last reply under the row, without switching apps. The ↗ button (or ↩) still jumps to the session.
- **The plan** is the Claude app's task list (update_plan), Claude Code's to-dos (TodoWrite) or its tasks (TaskCreate/TaskUpdate): done steps ticked, the one being worked on in blue, at most 7 shown around it. While a session works, its row says "Step 3 of 5" and the step.
- Read from the end of the session's own transcript (the last 1.5 MB), off the main thread, again whenever the file grows (checked every 5 seconds). Claude sessions only; Codex keeps its history differently.

### Claude app chats (Setup → Claude app chats)

- **Ordinary chats in the Claude app** (not only Claude Code) get the same four tools: a note when a long answer or research is done, progress, a question with options, a follow-up task. Setup adds one `masthead` entry under `mcpServers` in `~/Library/Application Support/Claude/claude_desktop_config.json` (previewed as a diff, backed up, undoable); quit and reopen the Claude app to pick it up.
- **Chats report only when Claude calls a tool.** Masthead tells chats (and only chats) to call `notch_notify` when a reply took real work (research, long writing, an artifact), not after quick replies. The first call in a chat asks you to allow the tool. To make it dependable, add a line to the Claude app's Settings → Profile preferences, such as "When a reply takes real work, call notch_notify with a one-line summary when it's done."
- **All chats share one row**, "Claude app chats" with a Chat badge; a click brings the Claude app forward. The app keeps chat history on claude.ai, so there is no peek and no list of every chat: only what a chat sends with the tools shows.
- **Questions from chats wait 50 seconds**, since the Claude app gives up on a tool call after about a minute.

### Calendar (⌘7)

- **Today's and tomorrow's events** from every calendar on the Mac (iCloud, Google, Exchange… as added in Internet Accounts), read-only; declined and cancelled ones are left out. "Use Calendar" on the page asks macOS once.
- **The meeting under way or next** sits on top with "in 12 min" or "now · 20 min left" and a **Join** button when the event has a Zoom, Meet, Teams, Webex, Slack huddle or similar https link (in its URL, location or notes). The same card shows on Today while the Calendar page is on the rail.
- **A heads-up** pops up a minute before each timed meeting (once per meeting, again if it moves), even during focus; a click joins the call. The tab shows a 1 while a meeting is on or within 10 minutes.

### Now playing (⌘8)

- **Spotify and Apple Music:** title, artist, album, playing or paused, and (Spotify) how far in. Read from the notifications both apps post on every change, so it needs no permission; the track appears at the first change after Masthead starts.
- **Play/pause, previous and next** go to that app through AppleScript, so macOS asks once per player (Automation). With the page's keyboard: space, ← and →. It never starts a player that isn't open. Browser tabs and other players aren't covered.

### Pull requests (the PRs page)

- **Every 2 minutes** Masthead asks GitHub, through your own `gh` command and sign-in, for your open pull requests and those waiting for your review: checks (passed, failed, running), review (approved, changes requested, needed), comments, draft. Click one to open it.
- **Alerts:** checks failing, checks passing after running, approved, changes requested, new comments, a new review request. The most important one shows (with "and 2 more updates"); a click opens it. Held while focusing.
- **The PRs tab's number** counts yours with failing checks or changes requested, plus reviews waiting for you.
- **Networks:** GitHub's search silently leaves out an organisation that only allows some networks (an IP allow list). Masthead asks about each organisation your session folders' git remotes belong to, and says so: "acme's pull requests show only from a network it allows (office or VPN)". Single sign-on that gh still needs is named the same way.
- Settings → Pull requests turns it off. Needs `gh` (Homebrew) signed in.

### Tasks and quick notes

The open notch has pages: Today, Sessions, Tasks, Notes, Clipboard, PRs, Calendar, Now playing; ⌘1–8 once it has the keyboard; Today is the wider first page with Sessions, Tasks and Focus cards.

- **Tasks** are typed in plain words: "review PR tomorrow 5pm", "send notes at 6pm", "demo Monday 10am", "renew the domain". The date words leave the title; a time already past today means tomorrow; a preview chip shows how it was read. The list goes overdue, today, no date, later. Tick to finish, hover for delete, right-click for Snooze 1 hour, Tomorrow at 9:00, Open Reminders.
- **Kept in Apple Reminders**, in a list called "Masthead" (made in your default account, iCloud when signed in), so they show on the iPhone. macOS asks once, from the "Use Reminders" button on the Tasks page. No alarms are set, so the Reminders app doesn't pop up its own banner on the Mac (the iPhone doesn't ring either).
- **Reminders pop up in the notch** when a task's time comes (checked every 15 seconds), with Snooze 10 min and Done, for 30 seconds; missed ones show as overdue.
- **Agents add follow-ups** with the `notch_task` tool (title, due in plain words, notes); the task notes say which agent and project.
- **Notes** is a scratch pad saved as you type (`~/Library/Application Support/Masthead/notes.txt`). ⌘↩ turns the caret's line into a task (list marks like "- [ ]" dropped).
- **A click in the open notch keeps it open** (to type) until esc, ⌃⌥N or a click elsewhere.

### Clipboard history

- **⌃⌥V** opens the notch on the Clipboard page with the keyboard: the last 20 things you copied, newest first (text, links, files, pictures). A **number** (or ↑↓ and ↩, or a click) puts that one back on the clipboard, closes the notch and hands the keyboard back; then **⌘V** as usual. ⌘⌫ removes the highlighted row. ⌃⌥V again closes it.
- **In memory only:** never written to disk, each kept at most 8 hours, all gone when Masthead quits. Pause and Clear are on the page; Settings → Clipboard history switches it off (which forgets everything).
- **Never kept:** copies a password manager marks (the nspasteboard.org markers), copies made in Passwords, Keychain Access, 1Password, Bitwarden or KeePassXC, copies arriving from an iPhone or iPad, the app's own writes, and text that looks like a password, key or token (GitHub, Slack, AWS, Anthropic and similar keys, JWTs, auth headers, passwords in URLs, signed links, NAME=secret lines, generated passwords, random keys). The page says in one line why the last copy was not kept. The rules miss plain-word passwords and unusual key formats.
- **macOS's paste privacy:** on macOS 27.2 a background read needs no permission (macOS reports "always allow"). Masthead checks that answer before each read and reads nothing if macOS would ask; the page then says where to allow it.
- Titles take the row's width; the details on the right only take what they need.
- **What it does not do:** paste for you (that needs Accessibility), search, pins. While a permission request or question card is waiting, ⌃⌥V does nothing, so a number can't answer a card by mistake.
- The Clipboard page is a visit: after the notch closes, the next hover opens the page you were on before.

### Focus timer

- **Start one** from Focus at the right of the page tabs (25, 45 or 60 minutes), or with **⌃⌥F** from anywhere; ⌃⌥F again pauses and resumes. Pause, +5 min and End are in the same place. It pauses when the Mac sleeps, and carries on after a Masthead restart.
- **The time left shows beside the notch** (or in the pill) while it runs.
- **Alerts that can wait are held:** finished, failed, waiting, stuck, usage, notes and the wrap-up offer. They're counted ("Waiting for you: 2 finished") and summed up when it ends ("Focus done · 25 min. While you focused: 2 finished."); a click opens the notch. Permission requests, questions, needs-you alerts, reminders and new screenshots still come through.
- **Background sound:** none, brown noise or pink noise, made on the fly (no sound files); change it from the notch or Settings.
- **Shortcuts:** Settings → Focus timer can run one of your Shortcuts when it starts and ends, e.g. to turn Do Not Disturb on and off.

### Clips (screenshots in the notch)

- **A new screenshot or screen recording pops up in the notch** for 7 seconds with its picture: drag it straight into the Claude chat (or any app), or click it to copy (a screenshot goes on the clipboard as the picture, so ⌘V in Claude pastes it).
- **The Clips strip** in the open notch keeps the last 6 for a day: drag one out, click to copy, hover for ×, right-click for Show in Finder. Clear empties it; files are never touched.
- **Drop files on the notch** (drag them up to it; it opens) and they wait in Clips too.
- **How screenshots are spotted:** macOS marks every screenshot and recording it saves, so any name and language works. Masthead watches the Screenshot app's Save to folder (Desktop by default) and follows it when it changes. Only captures made after Masthead started count; a renamed one keeps its clip, a deleted one leaves.
- **macOS asks once** whether Masthead may look in the Desktop (or Documents/Downloads). If you say no, Settings says where to allow it. With the Screenshot app's floating thumbnail on, a screenshot arrives when the thumbnail goes away.
- Settings → Screenshots turns it off.

### Usage and the day

- **Usage bars** show the 5-hour and 7-day limits, with a forecast: "At this pace you'll hit it around 16:40". Claude Code only; Codex doesn't publish limits.
  - In a terminal they come from the status line.
  - The Claude desktop app runs no status line, so the **masthead-usage mod** (`mods/masthead-usage`) sends the same readings and cost after each turn, in every session, desktop included. It is optional and installed by hand from the marketplace in `mods/` (the README's Set up section has the two commands); Claude Code reads it straight from that folder. The mod finds the helper through `~/Library/Application Support/Masthead/notch-hook`, a link the running app keeps pointed at itself, then in `/Applications` and `~/Applications`.
  - Remove it with `claude plugin uninstall masthead-usage@masthead`.
- **Wrap-up** (menu bar icon → Today's Wrap-up…, and offered at 18:00 if there was work): per project, what finished, Claude Code's cost estimate, pull requests and approvals. Copy as text.

### Updates
- **One look a day.** Masthead asks `api.github.com` for the newest published release of this repository and compares its tag with the running version, part by part as numbers ("0.10.0" is later than "0.9.2"). The request carries no cookies and says only which version is asking.
- **It only tells you.** A newer release shows one note in the notch ("Masthead 0.2.0 is out"); a click opens the release's page. After that the menu bar menu reads "Download Masthead 0.2.0…" in place of "Check for Updates…". Nothing is downloaded or installed.
- **The only link it opens** is an https page of this repository; any other link in GitHub's answer falls back to the releases page.
- **Check for Updates…** in the menu looks now and always answers: the newer release, "Masthead 0.1.0 is the newest release", or that GitHub couldn't be reached.
- **Settings → General** turns the daily look off. While focusing, the note is held with the other alerts that can wait.
- The version comes from the `VERSION` file, which `scripts/bundle.sh` writes into the app.

### Times

Times in the notch follow the Mac's 12 or 24-hour setting, like the windows.

### Look and wording

- Small text in the notch is at least 10.5 points and brighter than before, for screens that aren't Retina.
- The how-to line under each page and card shows for the first 40 opens, then only while the notch has the keyboard.
- On a screen without a notch the idle pill is just the binoculars; it widens when sessions run or a focus timer counts.
- Reduce Motion (System Settings) swaps the spring for a short ease and stops the working dot from pulsing.
- The working dot's pulse is played by the system (a Core Animation fade on the dot's own layer), so it costs the app nothing. As a SwiftUI animation that repeats forever it redrew the whole notch at every screen refresh: 22% of a processor core whenever an agent worked, now under 1%. Nothing in the notch may animate without end in SwiftUI; use `PulsingMark`.
- The notch springs when it opens, closes or changes what it shows. When only its height changes (another page, a peek, the next request, a card unfolded) the shape takes the new height in the same frame as the content, with no animation: a shape that followed even a sixth of a second later looked like a glitch.
- Settings has tabs (General, Notch pages, Approvals, Alerts, Focus, Clipboard & screenshots, Pull requests) and lists the shortcuts.
- The Activity window words requests and decisions like the cards ("Run a command · npm test", "Plan · …", "Answered", "Sent back"); the raw text is the tooltip.
- A task's actions (snooze an hour, tomorrow at 9:00, delete) show when the pointer is on its row.

### Setup and settings (menu bar icon)

- **Setup has four tabs:**
  - Claude Code hooks and status line, plus the MCP tools via `claude mcp add`.
  - Codex hooks (`~/.codex/hooks.json`).
  - Codex tools (`~/.codex/config.toml`).
  - Claude app chats (`claude_desktop_config.json`).
- **Every Setup change** is previewed as a diff, the file is backed up first, and it can be undone. The latest 10 copies of each file are kept, readable by you only (a settings file can hold keys).
- **Settings:** start at login, Touch ID and your phrases, Codex rules, keep awake, stuck alerts, sounds, and the wrap-up time.

## Checked so far

- **Automated:** 815 core checks and 166 round-trip checks pass (12 Dec 2026). The round trip runs on a hidden test copy with its own socket, activity log and settings. It covers:
  - approvals, Always (narrow only), plans with notes, the Touch ID flag
  - a long request unfolded before Allow answers it, Allow waiting a moment after a card comes on show, huge numbers not stopping the app
  - MCP progress, notes and questions through the real `notch-hook mcp` process, including a question dropped when the agent leaves
  - Codex answers, Codex rules, chained commands still asking, Codex sessions, stuck alerts for both agents
  - the ledger: cost, pull request, finished work
  - desktop app sessions: titles, one row per session, an inherited desktop id not trusted
  - focus: a finished alert held and counted, a permission request still coming, pause, +5, the summary
  - peek: the desktop app's plan and the last reply from a transcript, a later step picked up by itself
  - pull requests: yours and reviews waiting from a GitHub answer, a blocked organisation named, failing checks alerting first
  - tasks: plain-word dates, order, done, a reminder pop-up, `notch_task` through the real MCP process, notes saved, ⌘↩ on a note line
  - Claude's questions answered from the notch (Allow with the answers), a card answered in the app leaving by itself (transcript), a stopped session's card leaving
  - clips: screenshots and recordings in the test copy's own folder pop up, a look-alike file doesn't, a rename keeps its clip, a deleted one leaves, a dropped file waits (`MASTHEAD_SCREENSHOTS` points a test copy at its own folder)
- **Real Claude desktop app:** an approval from a desktop session reached the notch and Allow went back (5 Dec). A row click opens that exact session. A question (AskUserQuestion) answered in the notch reached Claude in a desktop session (5 Dec).
- **Real Claude Code** (`claude -p`, Haiku):
  - The session lifecycle and a denied request.
  - After adding the MCP tools: `claude mcp get masthead` reports **Connected**. Claude tried to call `notch_notify`, its permission card reached a test copy, and a Deny went back to Claude.
- **Pictures** of the question card, plan card, Touch ID card, dashboard with progress and cost, stuck and note alerts, Settings, Wrap-up, the Setup tabs, the new-screenshot pop-up and the Clips strip.

### Not checked yet, because each needs a person

- clicks and keys, hover
- the Touch ID prompt itself
- jump-back and typed replies (they ask for Automation permission once)
- live usage bars and the forecast over a real working hour
- the 18:00 wrap-up offer
- the peek and the PRs page by hand: clicking rows, space, a pull request alert from a real change, the page on an allowed network (office or VPN)
- clipboard history by hand: ⌃⌥V from the Claude app, a number, then ⌘V landing in Claude's message box (also pressed quickly); a real Finder multi-file copy, a ⌃⇧⌘4 screenshot and a browser's Copy Image landing as the right kind; a password copied in Passwords or Safari not being kept
- the focus timer by hand: ⌃⌥F, the sounds, a Shortcut running, pausing when the Mac sleeps
- tasks with real Reminders (the access prompt, the list, the iPhone), typing in the notch, ⌘↩ in Notes, a reminder popping at its time
- clips by hand: dragging one into Claude, clicking to copy and pasting, dropping files on the notch, a real screenshot arriving after the Desktop question is answered
- **Codex end to end:** not installed as a command here, though `~/.codex` exists
- a run on an Intel Mac

## Decisions made while building (open to change)

- **The bundle identifier is `dev.masthead.app`** (12 Dec, with the rename). Settle it before the first signed public release: macOS ties permissions, settings and the login item to it, so a later change means another carry-over.
- **⌃⌥V** opens the clipboard history. It is on by default because it was asked for; nothing is read before the first copy after launch.
- **⌃⌥F** starts or pauses the focus timer (Option-letter shortcuts type characters, so both use ⌃⌥). Focus sounds are off by default.
- **⌃⌥N** opens the notch and gives it the keyboard. ⌘A, ⌘N and ⌥A work only while the notch has focus, and never while you're typing in its text fields.
- **Always never sends a mode switch** (acceptEdits), folder access or a blanket rule. For Codex it keeps its own rule list, and never auto-answers risky commands.
- **Touch ID by default** for risky (red-label) requests, plus your phrases. Deny never needs Touch ID.
- **`notch_ask`** waits 10 minutes by default (30 s to 60 min allowed). Codex gets `tool_timeout_sec = 3700`, because its default 60 seconds would cut questions off.
- **A question is shown on every screen**, like approvals. Approvals come first.
- **Cost** is Claude Code's own estimate (API prices), counted per day from each session's running total. Codex shows no cost.
- **Typed replies** only go where no Accessibility permission is needed: Terminal, iTerm2, tmux.
- **The activity log, ledger and settings** stay on this Mac; nothing is sent anywhere. The only network use is the daily update check (a plain request to api.github.com; nothing about you or your sessions is sent) and your own `gh` asking GitHub for your pull requests every 2 minutes, if you leave that page on.
- **Tasks need Reminders access**; without it the Tasks page says how to allow it (no local fallback). A test copy never touches Reminders. Dates are read by macOS's own date detector, so some phrasings ("in 2 hours") may not be read.
- **Fixed 5 Dec:** with no sessions the notch re-laid itself out forever (100% CPU) and drew nothing; the panel also no longer plays macOS's appear animation.
- **Clips** keep a reference to the file, never a copy: 6 at most, for a day. Screenshots copied only to the clipboard (⌃ held) don't show in Clips, but they do land in the clipboard history (an earlier note here said background clipboard reads raise a macOS paste warning; on macOS 27.2 they don't). A screenshot is copied as the picture; recordings and other files as the file.
- **The folder is opened off the main thread**, because macOS's Desktop question waits for an answer; the notch and hooks keep working meanwhile. An ad-hoc signed build counts as a new app to macOS, so a rebuild may ask again.

## Renamed from Crowsnest

The app was called Crowsnest until 12 Dec 2026. The name changed everywhere: the app and its bundle identifier (`local.crowsnest.spike` → `dev.masthead.app`), the support folder, the socket, the `MASTHEAD_*` test variables, the MCP server (`crowsnest` → `masthead`, so the tools are now `mcp__masthead__notch_ask` and so on), and the mod (`crowsnest-usage@crowsnest` → `masthead-usage@masthead`).

**What Masthead does by itself**, the first time it starts on a Mac that had Crowsnest:
- It asks a running Crowsnest to quit, because two copies must never share the files. If Crowsnest is still there after five seconds, Masthead says so and quits instead.
- It moves `~/Library/Application Support/Crowsnest` to `…/Masthead`: the activity log, the sessions, the notes and Setup's backups. Nothing already in the new folder is replaced.
- It copies the settings saved under `local.crowsnest.spike`, once: the Touch ID switch, your phrases, the Codex rules and the rest.
- The first time Tasks is used, the Reminders list "Crowsnest" is renamed "Masthead"; its tasks stay in it.

**What you do once:**
1. Open Masthead, choose "Set Up Claude Code…", then "Preview install" and "Apply". The hooks and the status line then name Masthead's `notch-hook` instead of Crowsnest's.
2. In the same window, add the tools again. Claude Code gets the server `masthead` and the old `crowsnest` entry is taken out. Do the same on the Codex and Claude app tabs if you used them.
3. Swap the usage mod, if you had it:
   ```bash
   claude plugin uninstall crowsnest-usage@crowsnest
   claude plugin marketplace remove crowsnest
   claude plugin marketplace add "$PWD/mods"
   claude plugin install masthead-usage@masthead
   ```
4. Start new sessions. A session that was already running keeps the old hooks until it ends: it quietly falls back to the agent's own prompts.
5. macOS sees a new app, so it asks once more for Reminders, Calendar, Automation and the Desktop folder. If "Start at login" was on, turn it on again in Settings → General and remove Crowsnest under System Settings → General → Login Items.
6. Delete the old `Crowsnest.app`.

**Not renamed:** this project's folder, and the local signing certificate "Crowsnest Local Signing", which `scripts/bundle.sh` still uses when there is no "Masthead Local Signing". The old settings (`local.crowsnest.spike`) are left where they were; `defaults delete local.crowsnest.spike` removes them.

Setup only ever takes out an old `crowsnest` entry that starts `notch-hook`, since another tool may use that name.
