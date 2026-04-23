# Architecture & investigation notes

Documenting, end to end, **where every field in the statusline comes from**, **who fetches it**, and **why the design is the way it is**. If you're forking this and want to add something (cache hit ratio? token throughput? session_id?), this is the map.

## TL;DR

| Field shown | Source | Fetched by |
|---|---|---|
| Account email | `~/.claude.json` → `oauthAccount.emailAddress` | Statusline reads directly on every render |
| Quota 5h / 7d | stdin JSON → `rate_limits.*.used_percentage` | Claude Code (CLI) receives from Anthropic API headers on every model call |
| Context usage | stdin JSON → `context_window.*` | Claude Code, computed locally |
| Cost / duration | stdin JSON → `cost.*` | Claude Code, accumulated across the session |
| cwd / model / session_id / transcript_path | stdin JSON | Claude Code, per-turn snapshot |
| Git branch / dirty | `git` in `$cwd` | Statusline, cached 5s on disk |
| Conversation title | transcript `.jsonl` → `custom-title` entry | Statusline, greps the transcript file |

**No segment in this statusline performs a network call.** Everything is either already in memory (and piped to stdin) or on local disk.

## The render loop

Claude Code (the CLI process) invokes your statusline command once per conversation turn. It:

1. Serialises the current session state into JSON.
2. Spawns `bash ~/.claude/statusline.sh`.
3. Pipes the JSON to that process's stdin.
4. Reads stdout and renders it as the statusline.

Budget: the command must complete in roughly **300 ms**, otherwise the statusline feels laggy. Our script runs in ~15–30 ms on a warm machine — most of that is `jq` startup (~8 ms) and the one-shot read of `~/.claude.json` (~10 ms for 280 KB).

### Why one `jq` call, not ten

Each `jq` invocation spawns a process and initialises its JSON parser. On a status line that renders dozens of times per hour, that adds up. We do a single `jq` call that emits a shell-safe `@sh` stream of `VAR=VALUE` assignments, then `eval` them in-process. ~10× speedup over naive per-field extraction.

## The account email (live)

**Where Claude Code keeps it:** `~/.claude.json`, under the `oauthAccount` object:

```json
{
  "oauthAccount": {
    "accountUuid": "…",
    "emailAddress": "you@example.com",
    "organizationUuid": "…",
    "hasExtraUsageEnabled": false,
    "billingType": "…",
    ...
  }
}
```

**Why re-read it on every render?** Because `/login` rewrites this file **in place without restarting the CLI process**. The statusline reads the file, not the CLI's in-memory state — so the moment you `/login` into another account, the next render shows the new email. That's the whole reason this statusline works for the 99%-quota swap flow.

**Performance:** `~/.claude.json` is typically 200–400 KB (MCP configs, permissions, trust entries, etc.). A targeted `jq -r '.oauthAccount.emailAddress // empty'` completes in ~10 ms. No caching needed.

**Caveats:**

- If Claude Code is ever changed to keep auth in the keychain only, this field would disappear from the JSON. Currently (April 2026), it's there.
- `oauthAccount` is absent for API-key users; the script handles this with `// empty`.

## The rate-limit quota

This was the non-obvious one. The quota **is not** stored in any local file that `/usage` reads from. Things we checked and ruled out:

- `~/.claude/policy-limits.json` — only MCP/web restrictions.
- `~/.claude/stats-cache.json` — historical per-day message counts, no current quota.
- `~/.claude.json` — no `rate_limits` field there either.

**Where it actually lives:** in the statusline JSON itself, under `rate_limits`:

```json
"rate_limits": {
  "five_hour": {
    "used_percentage": 23.5,
    "resets_at": 1738425600
  },
  "seven_day": {
    "used_percentage": 41.2,
    "resets_at": 1738857600
  }
}
```

### Who fetches it, and when

Nobody explicitly pulls it. The Anthropic API **piggybacks** these numbers onto every model response (via headers and/or response metadata). Claude Code parses them, stores them in the session's in-memory state, and re-serialises them on each statusline render.

Consequences:

1. **No extra API calls, no polling cost, no extra latency.** The moment you get a response from the model, the quota has already updated.
2. **Fields are absent until the first response of the session.** A fresh session hitting the statusline before any model call won't have `rate_limits`. The script defaults to `-1` and hides the segment.
3. **API-key users never see these fields.** The server only sends them for Claude.ai subscription accounts (Pro / Max / Team).
4. **Staleness = zero turns.** As soon as you send a message, the number reflects the latest server-side state.
5. **`/usage` reads the same in-memory values.** It's not a separate endpoint — it's just a different presentation of the same data.

### Colour threshold rationale

We colour by `max(5h, 7d)` — whichever window is closer to its reset cap. The 5-hour window spikes hard during intensive sessions; the 7-day window accumulates gradually. Red on either is a signal to `/login` into the backup account.

## Context window

Straightforward arithmetic on fields Claude Code exposes:

```
current_usage = input_tokens + cache_creation_input_tokens + cache_read_input_tokens
pct           = current_usage * 100 / context_window_size
```

We include cache creation/read tokens in the total because they count against the context window even when they don't cost real money. Hiding them would underreport your real headroom.

## Cost & duration

- `cost.total_cost_usd` — session-cumulative USD, from Claude Code's internal meter.
- `cost.total_duration_ms` — session wall-clock, same source.

### The locale bug

```
$0,12  ← wrong   (Spanish/French/German macOS)
$0.12  ← right
```

**Root cause:** bash's `printf` builtin parses `%f` arguments through `strtod()`, which honours `LC_NUMERIC`. Under `es_ES.UTF-8`, `strtod("0.12")` fails because it expects `"0,12"`.

**Why the obvious fix fails:** `LC_ALL=C printf '$%.2f' "0.12"` **does not work** for bash builtins. The `VAR=val cmd` inline env syntax is only propagated to *external* commands, not builtins. Bash's own builtin keeps using the shell's existing locale.

**The fix:** use `awk` (external) with `LC_ALL=C`:

```bash
cost_display=$(LC_ALL=C awk -v c="$cost_usd" 'BEGIN{printf "$%.2f", c}')
```

awk is invoked as a subprocess with a C locale, so its printf uses POSIX decimal-point regardless of the shell's setting.

(If you're wondering why I know this in such detail: I debugged it live in this project. See commit history.)

## Git info caching

`git status` + `git diff --numstat` + `git ls-files --others` = three process spawns and multiple filesystem walks. On every turn that'd be noticeable.

We cache the result in `/tmp/.claude-statusline-git-<md5(cwd)>` with a 5-second TTL. The cache key is an md5 of `$cwd` so multiple projects don't stomp on each other. After 5 seconds the next render re-fetches and rewrites the file.

## Conversation title

When you run `/rename`, Claude Code writes a line like this into the session's transcript `.jsonl`:

```json
{"type":"custom-title","customTitle":"Refactor auth middleware",...}
```

We grep the transcript (found via `transcript_path` in stdin JSON) for that line and extract the title. This is cheap because `grep | head -1` short-circuits as soon as it finds one.

## What this statusline does NOT do

Conscious omissions, to keep the render fast and the line short:

- **Network calls of any kind.** If it's not already on stdin or in `~/.claude.json`, we don't fetch it.
- **Weather / unread email / pomodoro / etc.** This is a Claude Code statusline, not a tmux tab.
- **Subscription type (Pro / Max / Team).** Not in the stdin JSON, and not worth a `~/.claude.json` read on every render. Add `.oauthAccount.billingType` if you want it.
- **Model context *budget* vs. window.** Claude Code 4.6 onward has a separate "budget" concept; we render the raw window because the budget field isn't in the stdin JSON in all versions.

## Reference: stdin JSON shape

This is the envelope Claude Code pipes to your statusline. Undocumented fields may exist and change between releases — test before relying on them.

```json
{
  "workspace": { "current_dir": "…" },
  "model": { "display_name": "…", "id": "…" },
  "session_id": "…",
  "transcript_path": "…",
  "context_window": {
    "context_window_size": 200000,
    "current_usage": {
      "input_tokens": 0,
      "cache_creation_input_tokens": 0,
      "cache_read_input_tokens": 0,
      "output_tokens": 0
    }
  },
  "cost": {
    "total_cost_usd": 0.0,
    "total_duration_ms": 0
  },
  "rate_limits": {
    "five_hour": { "used_percentage": 0.0, "resets_at": 0 },
    "seven_day": { "used_percentage": 0.0, "resets_at": 0 }
  }
}
```

Official reference: <https://code.claude.com/docs/en/statusline.md>
