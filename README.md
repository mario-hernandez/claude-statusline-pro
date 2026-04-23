# claude-statusline-pro

> A pro statusline for [Claude Code](https://claude.com/claude-code) — tells you, at a glance, **which account is active**, **how much of your quota is left**, and everything else that matters, live on every turn.

![claude-statusline-pro hero](assets/hero.png)

<p align="center">
  <img alt="shell" src="https://img.shields.io/badge/shell-bash-4EAA25?style=flat-square&logo=gnu-bash&logoColor=white">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-blue?style=flat-square">
  <img alt="platform" src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux-lightgrey?style=flat-square">
  <img alt="deps" src="https://img.shields.io/badge/deps-jq%20%2B%20awk-green?style=flat-square">
</p>

---

## Why

You're deep into a session. You hit `/usage`, see **99%**, `/login` into a second account, and then realise you also need `/chrome` to reconnect the browser extension. Now multiply that by five switches a day.

**You need to see, at all times:**

- Which account is currently active (so you know when Chrome needs re-linking)
- How close you are to the 5h / 7d rate limit (so you can plan the swap before it forces you)

Claude Code already pipes all of this data into your statusline as JSON on every render — the default statusline just doesn't show it. This project does.

## What you get

```
◉ you@example.com  │  5h 12% · 7d 18%  │  my-project  │  ⎇ main  │  Opus 4.7  │  ▓░░░░░░░░░ 8% · 15K/200K  │  $0.42 · 2m15s
```

| Segment | What it tells you |
|---|---|
| **◉ email** (bold amber) | The OAuth account currently logged into Claude Code. Updates live on `/login`. |
| **5h % · 7d %** (green / yellow / red) | Your Pro/Max subscription rate limit, both windows. Colour reflects whichever is closer to 100%. |
| **conversation title** | Whatever you set with `/rename`, if any. |
| **cwd** (cyan) | Current workspace directory. |
| **⎇ branch** (yellow) | Git branch + counts: `+staged ~modified ?untracked`. Cached 5s. |
| **model** (magenta) | Active model. |
| **context bar** (green / yellow / red) | Tokens used out of the window. |
| **$ · time** (dim) | Cumulative session cost and wall-clock time. |

Everything is sourced from the JSON Claude Code pipes in — **no extra API calls, no polling, no dependencies beyond `jq` and `awk`**.

## Install

**Requirements:** `bash`, `jq`, `awk`, `git`. macOS and Linux are supported.

```bash
git clone https://github.com/mario-hernandez/claude-statusline-pro.git ~/claude-statusline-pro
bash ~/claude-statusline-pro/install.sh
```

The installer copies `statusline.sh` into `~/.claude/`, backs up any existing `settings.json`, and adds the statusLine entry. Restart Claude Code and you're done.

**Prefer manual?** See [Manual install](#manual-install).

## Configuration

The only knob is an optional env var:

| Variable | Default | Effect |
|---|---|---|
| `STATUSLINE_DIR_PREFIX` | `/Desarrollo/` | When `$cwd` contains this string, the path is shown relative to it. Set it to your own projects root, e.g. `/dev/`, `/src/`, `/workspace/`. |

Set it in your shell profile:

```bash
export STATUSLINE_DIR_PREFIX=/src/
```

## Colour thresholds

| Metric | 🟢 Green | 🟡 Yellow | 🔴 Red |
|---|---|---|---|
| Context window | <40% | 40–70% | ≥70% |
| Quota (max of 5h/7d) | <40% | 40–70% | ≥70% |

When either quota goes red, it's time to `/login` into a backup account.

## How it works (short version)

Claude Code invokes your statusline command **once per conversation turn**, piping a JSON blob like this to stdin:

```json
{
  "workspace": { "current_dir": "/Users/you/src/my-project" },
  "model": { "display_name": "Opus 4.7" },
  "context_window": { "context_window_size": 200000, "current_usage": { ... } },
  "cost": { "total_cost_usd": 0.42, "total_duration_ms": 135000 },
  "rate_limits": {
    "five_hour": { "used_percentage": 12.3, "resets_at": 1738425600 },
    "seven_day": { "used_percentage": 18.7, "resets_at": 1738857600 }
  }
}
```

The active account email isn't in that blob, so the script reads it from `~/.claude.json` → `oauthAccount.emailAddress`.

**The key insight:** Claude Code doesn't *pull* the quota data — the Anthropic API piggybacks it on every model response. So when you see red, that number is already authoritative, no polling cost, no extra latency. Full write-up in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Manual install

1. Copy `statusline.sh` to `~/.claude/statusline.sh` and `chmod +x` it.
2. Edit `~/.claude/settings.json` and add:
   ```json
   "statusLine": {
     "type": "command",
     "command": "bash ~/.claude/statusline.sh"
   }
   ```
3. Restart Claude Code.

## FAQ

**The quota segment isn't showing up.**
It only appears for Claude.ai Pro / Max / Team subscriptions, and only *after* the first API response of the session. API-key users won't see it because the backend doesn't send `rate_limits`.

**The email doesn't change after I `/login`.**
The statusline re-renders on every turn, so just send a new message (or hit Enter on an empty one). It reads `~/.claude.json` live — no restart needed.

**`$0,12` instead of `$0.12` on Spanish/French/German macOS?**
Fixed in this script via `LC_ALL=C awk`. If you're porting code from the default statusline, note that bash's `printf` builtin silently ignores `LC_ALL=C` prefix and breaks on dot decimals under non-C locales — use `awk` instead.

**Can I use this with Claude Code in the IDE extensions?**
No. Statuslines are a CLI-only feature.

**Does it work on Windows?**
Git Bash / WSL should work. Native PowerShell is not supported.

## License

MIT — see [LICENSE](LICENSE).

## Acknowledgements

Built from a live investigation into where Claude Code sources its account and usage data. Thanks to the Claude Code team for piping the rate-limit fields into statusline JSON — they're in [the official docs](https://code.claude.com/docs/en/statusline.md) but easy to miss.
