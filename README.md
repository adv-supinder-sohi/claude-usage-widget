# Claude usage widget for Windows

A small desktop card that shows your Claude plan limits at a glance: how much of the **current session** (5-hour window) and of the **week** you have used, and when each resets. The figures are the same ones `/usage` shows in Claude Code.

![The widget, light and dark](screenshot.png)

> **Unofficial.** Made by a Claude user, not by Anthropic, and not endorsed by them. It uses the same sign-in and usage service Claude Code itself uses; these are not public, documented APIs and may change or stop working at any time.

## What you need

- Windows 10 or 11. Nothing to install: it runs on Windows PowerShell 5.1, which every Windows has.
- **Claude Code** (the terminal version), signed in with a Claude Pro, Max, Team or Enterprise account. The widget borrows that sign-in. ([Install Claude Code](https://docs.anthropic.com/en/docs/claude-code))

## Install

1. Click **Code > Download ZIP** on this page and unzip it somewhere permanent, for example `Documents\Claude Usage Widget`.
2. Double-click **`Create Shortcut.cmd`**. It puts a **Claude Usage** shortcut on your Desktop and opens the widget.

If Windows warns about the file, right-click `Create Shortcut.cmd` > **Properties** > tick **Unblock** > OK, then try again. Or in PowerShell, inside the folder:

```powershell
Get-ChildItem | Unblock-File
```

## Use

- **Drag** it anywhere. It remembers the spot.
- **⟳** refreshes. It also refreshes by itself every 5 minutes.
- **Right-click** for: Refresh now, Dark look, Renew sign-in automatically, Always on top, Start with Windows, Open widget folder, Close widget.
- **Hover** to see token counts from your own Claude Code history (today, last 7 days).
- Bars turn orange at 75% and red at 90%.

| Row | Meaning |
|---|---|
| Current session | Share of your 5-hour limit used, and when it resets. |
| Weekly · All models | Share of your weekly limit used, and the day it resets. |
| Other weekly rows | Only shown if your plan has a separate limit (for example Opus or Sonnet). |

To remove it: untick **Start with Windows** if you turned it on, close the widget, then delete the folder and the Desktop shortcut.

## Your sign-in and privacy

- The widget reads the sign-in Claude Code saved in `%USERPROFILE%\.claude\.credentials.json` and sends it **only** to Anthropic (`api.anthropic.com`, and `platform.claude.com` / `console.anthropic.com` for renewal). It is never shown, logged, or sent anywhere else. No analytics, no other network calls.
- **Auto-renew (on by default).** The sign-in lasts about 8 hours, and only the terminal version of Claude Code renews it. So that the widget keeps working while you use other Claude apps, it renews the sign-in itself, the same way Claude Code does, and saves the new one back into the same file, so Claude Code keeps working too. Before its first renewal it saves one copy of the old file as `.credentials.json.widget-backup` in the same folder (that old sign-in stops working after renewal; delete the copy whenever you like).
  - Don't want the widget to touch your sign-in file? Right-click > untick **Renew sign-in automatically**. Then run `claude` in a terminal when the widget says the sign-in has expired.
- The widget shows the account Claude Code is signed in with. To switch accounts, run `claude`, type `/login`, then `/exit`.
- Its own files live in the `data` folder next to the script: last figures, window position, and daily token counts. No message text.

## Troubleshooting

| The widget says | Do this |
|---|---|
| Not signed in / Sign-in expired | Open PowerShell, run `claude`, then `/exit`. If `claude` is "not recognized", run `& "$env:USERPROFILE\.local\bin\claude.exe"` instead. |
| Could not renew the sign-in | Same as above; log in again if asked. Details are in `data\renew-log.txt` (no secrets in it). |
| Offline - showing last known figures | No internet, or Anthropic's service is down. It retries every 5 minutes. |
| Shows only "Session time used" | It has not got official figures yet; this is an estimate from your local Claude Code history. |

## How it works (for developers)

One file, `UsageWidget.ps1`: Windows PowerShell 5.1 + WPF. No exe, so tools such as Smart App Control that block unsigned programs don't block it. The shortcut runs `conhost.exe --headless powershell.exe -ExecutionPolicy Bypass -File UsageWidget.ps1` so no console window shows. Only one copy runs at a time (mutex `Local\ClaudeUsageWidget`).

- **Limits:** `GET https://api.anthropic.com/api/oauth/usage`, headers `Authorization: Bearer <claudeAiOauth.accessToken>` and `anthropic-beta: oauth-2025-04-20`. Every top-level field with a `utilization` number becomes a row (`five_hour`, `seven_day`, `seven_day_opus`, ..., each with `resets_at`); display names are in `$LimitNames`. The last good answer is cached in `data\official.json`.
- **Renewal (`Update-SignIn`):** when the token expires within 5 minutes, `POST {grant_type:"refresh_token", refresh_token, client_id}` to `https://platform.claude.com/v1/oauth/token` (fallback `console.anthropic.com`), using Claude Code's public client id. A custom User-Agent is needed (PowerShell's default got HTTP 429). The reply rotates the refresh token, so the new tokens are written back at once (temp file + move, other fields kept). **Never call this endpoint without saving the result**, or the old refresh token is lost and the user must log in again.
- **Local token counts:** reads new lines of `%USERPROFILE%\.claude\projects\**\*.jsonl`, counts each assistant reply once by `message.id`, and keeps daily totals in `data\history.json`, so they survive Claude Code deleting old transcripts. "Tokens" there means input + output + cache writes (cache reads are left out).
- **Test modes:** `powershell -File UsageWidget.ps1 -Once` prints everything as text; `-Snapshot out.png` draws the widget to a picture.
- The script file must stay **UTF-8 with BOM**, or PowerShell 5.1 garbles the symbols.
- PowerShell gotcha: `[math]::Min(1, 0.23)` returns 0 (integer overload); use `1.0`.

Ideas welcome: open an issue or a pull request.

## Licence

MIT. See [LICENSE](LICENSE).
