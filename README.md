# claude-desktop-account-switch

[![CI](https://github.com/rashadshayoup/claude-desktop-account-switch/actions/workflows/ci.yml/badge.svg)](https://github.com/rashadshayoup/claude-desktop-account-switch/actions/workflows/ci.yml)

One-click account switching for **Claude Desktop on Windows** that keeps your **Code tab sessions in
the sidebar of both accounts**.

If you use two Claude accounts on one PC (for example a personal and a work Pro plan), every
Code session you start shows up only in the sidebar of the account you started it in. Switch
accounts and your sessions are gone from the list, even though their history is still on disk.
This tool copies the sidebar entries across before you switch, so both accounts see every session.

> Unofficial. Not made or supported by Anthropic. It only touches the sidebar index files described
> below, never your login, tokens or chat history. Use at your own risk.

## What it does

Double-click **Switch Claude account** on your desktop and it:

1. Stops if a Claude Code CLI (`claude` in a terminal) is running, so it never changes files under a live session.
2. Closes Claude Desktop politely and waits for it to exit (asks before force-closing it).
3. Syncs the Code session sidebar between your two accounts.
4. Reopens Claude Desktop.

Then you switch account in Claude as usual: **Settings > Log out**, and sign in with the other
account. Your Code sessions are there.

## Requirements

- Windows 10 or 11
- Claude Desktop from the Microsoft Store / MSIX installer (the one that keeps its data in
  `%LOCALAPPDATA%\Claude-Data\claude_*`)
- Windows PowerShell 5.1 (built into Windows; nothing to install)
- You have signed in to **both** accounts in Claude Desktop at least once and opened the **Code**
  tab in each, so each account has its folder

## Install

1. Download this repository (**Code > Download ZIP**) and unzip it somewhere permanent, for
   example `C:\Tools\claude-desktop-account-switch`. The shortcut points at this folder, so don't
   delete or move it later.
2. Open PowerShell in that folder and run:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\src\Install-SwitchShortcut.ps1
   ```

   This puts a **Switch Claude account** shortcut on your desktop.

3. Optional first check, a dry run that changes nothing. Quit Claude Desktop first, then:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\src\Sync-ClaudeSessions.ps1 -WhatIf
   ```

   It prints which two accounts it found and what it would copy.

## How it finds your two accounts

Claude Desktop keeps the Code sidebar index at:

```
%LOCALAPPDATA%\Claude-Data\claude_<id>\claude-code-sessions\<account>\<organization>\
    local_<session>.json      one file per session in the sidebar
    deleted_<session>         marker for a session you deleted
    archived-sessions.idx     which sessions are archived
```

Each account folder can hold more than one organization folder, but usually only one of them
has sessions. The tool picks, for every account, the organization folder with the most sessions,
and syncs two accounts that have sessions. Account folders are long IDs, so each account is shown
with its three most recent session titles. That way you can tell which account is which:

```
Account A: 1a2b...\3c4d... (35 sessions, last used 2026-12-11)
      - Budget spreadsheet
      - Weekly report script
Account B: 5e6f...\7a8b... (39 sessions, last used 2026-12-10)
      - VPN troubleshooting
      - Website redesign
```

- **Two found:** it uses them and shows them as above.
- **One found:** sign in to the other account in Claude Desktop, open the Code tab once (start a
  session if needed), quit Claude, and run it again.
- **Three or more found:** it shows a numbered list of the accounts, each with its titles, and asks
  which two to sync (type e.g. `1 3`). Your choice is saved in `accounts.txt` next to `src`. Later
  runs, including the switch shortcut, use the saved choice without asking. Run
  `.\src\Sync-ClaudeSessions.ps1 -Reselect` to pick again. You can also skip the picker and name
  the two yourself:

  ```powershell
  .\src\Sync-ClaudeSessions.ps1 -AccountA '<account>\<organization>' -AccountB '<account>\<organization>'
  ```

  `-NoPrompt` never asks: with three or more accounts and no saved choice it lists them and exits.

`-SessionsRoot` overrides the data folder if yours is somewhere else.

## Sync rules

The plain sync is additive and never overwrites anything:

- A session that exists in one account and not the other is copied over.
- A session you deleted in one account (`deleted_<id>`) is marked deleted in the other too, unless
  the other account already has it.
- A session that is archived in the account it came from is archived in the account it was copied to.
- Each copy is checked by SHA-256 hash. A file that already exists is never replaced.
- With `-WhatIf` nothing is changed; it only prints the plan.

With `-Refresh` (the desktop shortcut uses it), the sync also handles a session that exists in both
accounts. The copy with the later `lastActivityAt` is the newer one, and it is copied over the older
one. `completedTurns` is counted separately in each account, so it only breaks a tie when the two
times are equal or missing. Before it copies, it saves the older file next to it as `*.bak-<time>`.

The session history itself (`%USERPROFILE%\.claude\projects`) is shared by both accounts on the
same Windows user, so only the sidebar entries need copying.

## Exit codes

| Script | 0 | 1 | Other |
| --- | --- | --- | --- |
| `Sync-ClaudeSessions.ps1` | synced (or dry run done) | stopped before changing anything: Claude is running, folders not found, or accounts unclear | 2: an error during the sync |
| `Switch-ClaudeAccount.ps1` | synced and Claude reopened | stopped before syncing | the sync's own code |

## Switch options

`Switch-ClaudeAccount.ps1` accepts:

- `-WhatIf`: dry run of the sync (still closes and reopens Claude)
- `-Refresh`: also bring the older copy of a shared session up to the newer one (see Sync rules)
- `-Force`: force-close Claude Desktop without asking if it doesn't close in time
- `-TimeoutSec 20`: how long to wait for Claude to close
- `-NoPause`: don't keep the window open at the end

## Run the tests

The tests use Pester 3.4, which ships with Windows PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-Pester .\tests"
```

CI runs the same tests on `windows-latest` on every push and pull request, together with PSScriptAnalyzer and a gitleaks secret scan.

## Limitations

- Windows and the Microsoft Store / MSIX build of Claude Desktop only.
- Exactly two accounts at a time.
- It relies on Claude Desktop's current, undocumented folder layout. If an app update changes it,
  the tool stops with "folder not found" or "need 2" instead of guessing.

## License

MIT. See [LICENSE](LICENSE).
