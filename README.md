# Masthead

A Mac app that puts Claude Code and Codex sessions, permission requests and agents' questions in the MacBook notch (a pill on screens without a notch).

You allow or deny a request without switching windows, answer an agent's question, and see when a session finishes, fails or waits for you. Masthead is free and open source (MIT).

<img src="docs/approval-card.png" width="528" alt="A permission request in the notch: the command, a risk label, and Deny, Always and Allow">

## Install

Masthead needs macOS 14 or later, and Claude Code (in a terminal or in the Claude desktop app) or Codex. One build covers Apple silicon and Intel. It was built and used on Apple silicon; the Intel half has never run on an Intel Mac.

Download the latest release from <https://github.com/ayush-905/Masthead/releases/latest>. Each release has two files, `Masthead-<version>.dmg` and `Masthead-<version>.zip`. The first public version is 0.1.0.

Masthead is not notarised by Apple. It is signed with a self-signed certificate, so macOS refuses to open it the first time. Either route below gets past that. On a company-managed Mac that blocks apps that aren't notarised, neither may work.

**With the DMG**

1. Open the DMG and drag Masthead to Applications.
2. Try to open Masthead once. macOS refuses.
3. Open System Settings → Privacy & Security and click **Open Anyway**.

Instead of steps 2 and 3, you can clear the download flag in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Masthead.app
```

**With the zip**

Unzip it, then run this in Terminal from the unzipped folder:

```bash
bash install.sh
```

The script copies the app to `/Applications`, clears the download flag and opens it. The zip also holds `INSTALL.txt` and the optional usage mod (`mods/`).

## Set up

1. Click the binoculars in the menu bar and choose "Set Up Claude Code…".
2. Click "Preview install", then "Apply". You see the exact change to `~/.claude/settings.json` before it is made, a copy of the old file is kept, and "Preview removal" undoes it.
3. Start a new Claude Code session. Sessions that were already running don't pick up the hooks.
4. Ask for something that writes a file, such as "create hello.txt". A card drops from the notch. Click Allow, or press ⌃⌥A from any app.
5. Two more things to try: ask for a plan in plan mode, and a card with Approve and Send back appears; ask for something risky in a throwaway folder, such as `rm -rf build`, and Allow asks for Touch ID.

If no card appears, open the menu: it reads "Set Up Claude Code… (not set up)" when the hooks are missing. If you move `Masthead.app` after Setup, open Setup and apply again, because the hooks name the app's place.

**Codex.** The same window has tabs for Codex hooks (`~/.codex/hooks.json`) and Codex tools (`~/.codex/config.toml`). Each change is previewed as a diff, backed up and undoable, like the first. After applying, open `/hooks` in Codex (or Settings → Hooks in its app) and trust Masthead's hooks. Codex is covered by the automated tests on a test copy, but has not been run end to end with a real Codex install.

**MCP tools (optional).** On the Claude Code tab, "Add to every session" gives agents four tools: `notch_progress`, `notch_ask`, `notch_notify` and `notch_task`. The "Claude app chats" tab gives ordinary chats in the Claude desktop app the same tools; quit and reopen the Claude app to pick them up. To try one, ask Claude: "use notch_ask to ask me whether to use tabs or spaces". Claude asks permission for the tool (Allow it, or press Always to stop it asking), then the question appears in the notch.

**Usage limits in the Claude desktop app (optional).** In a terminal, usage comes from Claude Code's status line. The desktop app runs no status line, so a small mod sends the same readings. From a clone of this repository (with the zip, follow `INSTALL.txt` instead):

```bash
claude plugin marketplace add "$PWD/mods"
claude plugin install masthead-usage@masthead
```

## What it does

Version 0.1.0 is the first public release. [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) has the full notes on each feature, and lists what has been checked and what has not yet been checked by hand.

**Approvals**
- A permission request shows as a card: the command or file, a risk label, a red and green diff for edits, and Deny, Always and Allow. To deny with a note, type what the agent should do instead, then press Deny; the agent gets your words.
- Nothing is allowed unseen. When a request is longer than the card shows, the card says "Part of this request is not shown" and Allow reads **Show all**. The first press unfolds the whole request, and only a later press allows it. Characters that draw nothing or turn text around are spelled out (`⟨U+202E⟩`), and links in an agent's plan or reply can't be clicked.
- Allow does nothing in the first 0.8 seconds after a card comes on show, so a press meant for one request never answers the next.
- Risky requests (`rm -rf`, `sudo`, a force push and the like), and any request containing one of your phrases (Settings), ask for Touch ID or the Mac password before Allow. This is on by default.
- The risk label is a hint, not a guarantee. It can be fooled, and a request with no label is not a safe request. Read the command.
- Always saves one narrow rule, never a mode switch or a blanket rule. For Claude Code that is one of Claude Code's own allow rules, such as `Bash(git push:*)` or one MCP tool. Codex can't save rules from a hook, so Masthead keeps its own list (shown in Settings): one or two leading words, nothing chained, never a risky command. Matching Codex requests are then answered without a card.
- If Masthead isn't running, or you don't answer, the agent asks in its own window as before. Nothing is ever allowed because Masthead was away.
- A card answered in the Claude app or the terminal leaves the notch within a second.

**Questions and plans**
- A plan from Claude Code's plan mode shows as a plan card: Approve, or Send back with notes that go to Claude.
- Claude's own questions (AskUserQuestion) show as a question card: the options with their descriptions, pick-any checkboxes, several questions as tabs, and your own typed answer. "Answer in Claude app" leaves the question to the app instead.

**Agents talking to you (the optional MCP tools)**
- `notch_progress` puts a status line and a progress bar on the agent's session row.
- `notch_ask` shows a question with 2 to 6 options. The agent waits for your pick, up to 10 minutes by default.
- `notch_notify` shows a short note with a sound.
- `notch_task` adds a follow-up to your tasks.
- If Masthead isn't running, the tools tell the agent to ask in the chat instead.
- Chats in the Claude desktop app share one row, "Claude app chats", and report only when Claude calls a tool. Their questions wait 50 seconds, because the Claude app gives up on a tool call after about a minute.

**Sessions**
- Hover over the notch or press ⌃⌥N to open it. The Sessions page lists every session with its name, status, agent, model, Claude Code's cost estimate and progress.
- The closed notch shows one dot per session, coloured by state (needs you, waiting, working, finished, failed, idle), with your usage beside them.
- On the Sessions page, click a session to peek at its plan, Claude's last reply and the last five things the agent did, without switching apps (Claude sessions only). The ↗ button jumps back to its terminal tab, or to that exact session in the Claude desktop app; macOS asks for Automation permission once.
- A finished session says what changed since your last prompt, such as "2 files changed · tests pass" or "tests not run" (Claude sessions only).
- In Terminal, iTerm2 and tmux sessions, a reply button types a line into the session. The Claude desktop app can't be typed into.
- When two sessions change the same file within 10 minutes, or a git command that discards work is asked for in a folder another session is working in, Masthead warns. It is a warning only: nothing is blocked.
- The Mac doesn't idle-sleep while an agent works. This is on by default; Settings → General turns it off.

**Alerts**
- Finished, failed, waiting, needs you, a usage limit at 90%, stuck (the same command failed three times), and agents' notes. Alerts stay quiet only for the session you're looking at.
- Every alert stays in a list in the open notch after its few seconds on screen: the latest 20, for 8 hours, in memory only.

**Usage and cost**
- Bars for the 5-hour and 7-day limits, with a forecast: "At this pace you'll hit it around 16:40". Claude Code only; Codex doesn't publish limits. Sessions in the Claude desktop app need the optional usage mod (see Set up).
- Cost is Claude Code's own estimate, at API prices. Codex shows no cost.
- Wrap-up (menu bar icon → Today's Wrap-up…, and offered at 18:00 if there was work) lists, per project, what finished, the cost estimate, pull requests and approvals.

**The rest of the notch.** The open notch has pages: Today, Sessions, Tasks, Notes, Clipboard, PRs, Calendar and Now playing. Today, the first page, shows the sessions and tasks that matter most, the focus timer, usage and recent alerts. Settings → Notch pages hides the pages you don't use.

<img src="docs/today.png" width="740" alt="The Today page in the open notch: sessions, tasks, the focus timer and the usage limits">

- Tasks: typed in plain words ("review PR tomorrow 5pm") and kept in Apple Reminders, in a list called "Masthead", so they show on the iPhone. A reminder pops up in the notch when a task's time comes. Reminders is used only after you click "Use Reminders".
- Notes: a scratch pad saved as you type.
- Focus timer: 25, 45 or 60 minutes, with optional brown or pink noise. Alerts that can wait are held and summed up at the end. Permission requests, questions, needs-you alerts, reminders and new screenshots still come through.
- Clipboard history: the last 20 things you copied, in memory only, for 8 hours at most. On by default. Copies from password managers, and text that looks like a password, key or token, are not kept; the rules miss plain-word passwords and unusual key formats. It does not paste for you. Settings → Clipboard & screenshots turns it off.
- Screenshots: a new screenshot or screen recording pops up in the notch, to drag into a chat or click to copy. The last 6 wait in a strip for a day; the files are never touched. On by default. macOS asks once whether Masthead may look in the Desktop folder. Settings → Clipboard & screenshots turns it off.
- Pull requests: every 2 minutes your own `gh` command asks GitHub for your open pull requests and those waiting for your review, with alerts for checks, reviews and comments. On by default; without `gh` signed in nothing happens. Settings → Pull requests turns it off.
- Calendar: today's and tomorrow's events from every calendar on the Mac, read-only, with a Join button for calls and a heads-up a minute before each timed meeting. Used only after you click "Use Calendar".
- Now playing: the track in Spotify or Apple Music, with play/pause, previous and next. macOS asks for Automation permission once per player.

**Keyboard shortcuts** (⌃ is Control, ⌥ is Option, ⌘ is Command)

| Keys | What they do |
| --- | --- |
| ⌃⌥N | Open the notch and give it the keyboard |
| ⌃⌥A, ⌃⌥D | Allow or deny the request on show, from any app. They exist only while a request waits, never answer a question card, and Allow still asks for Touch ID where the card would. Settings → Approvals turns them off |
| ⌃⌥V | Open clipboard history |
| ⌃⌥F | Start the focus timer; again to pause and resume |
| ⌘A, ⌘N, ⌥A | Allow, Deny and Always on a card, while the notch has the keyboard |
| 1–9, ↩, Tab | Answer a question card |
| ⌘1–8 | Switch pages in the open notch |

## Privacy and security

**What stays on the Mac.** Everything Masthead keeps is in `~/Library/Application Support/Masthead/`, a folder only you can open:
- `activity.sqlite`: every decision with the tool, the project folder's name and up to 2,000 characters of the command, path or plan; the day's cost, finished lines and pull request links.
- `sessions.json`: the running sessions, with the first line of the last prompt or reply.
- `notes.txt`: the Notes page.
- `Backups/`: the latest 10 copies of each settings file Setup changed, readable by you only.
- Not in that folder: clipboard history is kept in memory only, and tasks live in Apple Reminders.

**Network use.** This is the complete list. Nothing else is sent anywhere.
- The update check, once a day: a plain request to api.github.com that says which Masthead version is asking. Nothing about you or your sessions is sent. Settings → General turns it off.
- Your own `gh` command asking GitHub for your pull requests every 2 minutes, if you leave that page on. Settings → Pull requests turns it off.

**Who Masthead trusts.** Claude Code and Codex reach the app through `notch-hook`, a small command inside it, over a Unix socket in the same folder. The socket is owner-only and the app checks the caller's user, so other users of the Mac can't reach it. Any program running as you can: it can show cards and alerts, and it can report sessions. It cannot answer a card (only a click, a key or Touch ID does that), and it cannot use the test commands, which the released app refuses.

**What it does not protect against.**
- A program that already runs as you. Such a program could edit `~/.claude/settings.json` directly. It can also change the Touch ID switch, your phrases and the Codex rules, which are ordinary preferences (`defaults read dev.masthead.app`). A request to do that with `defaults`, or to edit the preferences file, is labelled risky.
- Misleading text on a card. The agent writes the command's description, the plan and a question's options. Read the command itself.

**Reporting a problem.** If you find a way to get a request allowed without the person, or to read what the app holds, please report it privately before opening a public issue: use "Report a vulnerability" on the repository's [Security tab](https://github.com/ayush-905/Masthead/security).

## Updates

Masthead asks GitHub once a day whether a newer release exists, and shows a note in the notch when there is one. A click on the note, or "Download Masthead …" in the menu bar menu, opens the release's page; install the new version the same way as the first. "Check for Updates…" in the same menu looks at once. Masthead never downloads or installs anything by itself. Settings → General turns the check off.

## Remove it

1. Binoculars → "Set Up Claude Code…" → "Preview removal" → "Apply". Press "Remove" beside the tools if you added them. Do the same on the Codex and Claude app tabs if you used them. Do this before deleting the app, or Claude Code will report a missing hook command.
2. Quit Masthead from its menu and delete `/Applications/Masthead.app`.
3. To leave nothing behind:

```bash
rm -rf ~/Library/"Application Support"/Masthead
defaults delete dev.masthead.app
# only if you added the usage mod:
claude plugin uninstall masthead-usage@masthead
claude plugin marketplace remove masthead
```

## Build from source

Building needs only Apple's command line tools, not Xcode. Tests, the test build and the rest are in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). From a clone of this repository:

```bash
scripts/bundle.sh   # builds build/Masthead.app
scripts/run.sh      # starts it
```

## Licence

MIT. See [LICENSE](LICENSE).

---

Masthead was called Crowsnest until December 2026. If you had the Crowsnest preview, see "Renamed from Crowsnest" in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
