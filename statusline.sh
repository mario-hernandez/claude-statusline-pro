#!/bin/bash
#
# claude-statusline-pro — a pro statusline for Claude Code
#
# Renders, in order:
#   ◉ active account email   — live-updates on /login (read from ~/.claude.json)
#   quota 5h% · 7d%          — Pro/Max subscription rate limits (green/yellow/red)
#   conversation title       — set via /rename (from transcript)
#   cwd                      — abbreviated if under $STATUSLINE_DIR_PREFIX
#   git branch + dirty       — cached 5s; shows +staged ~modified ?untracked
#   model name               — Opus / Sonnet / Haiku / ...
#   context progress bar     — tokens used vs. context window
#   $cost · session time     — dim, only when present
#
# Optional env vars:
#   STATUSLINE_DIR_PREFIX   — directory path under which cwd gets abbreviated (default: /Desarrollo/)
#
# Source: https://github.com/mario-hernandez/claude-statusline-pro
# License: MIT

set -u

# Read JSON input from stdin (Claude Code pipes it on every render)
input=$(cat)

# Single jq call extracts everything we need (one process instead of ~10)
eval "$(echo "$input" | jq -r '
  @sh "cwd=\(.workspace.current_dir)",
  @sh "model_name=\(.model.display_name)",
  @sh "session_id=\(.session_id)",
  @sh "transcript_path=\(.transcript_path)",
  @sh "ctx_size=\(.context_window.context_window_size // 0)",
  @sh "input_tokens=\(.context_window.current_usage.input_tokens // 0)",
  @sh "cache_creation=\(.context_window.current_usage.cache_creation_input_tokens // 0)",
  @sh "cache_read=\(.context_window.current_usage.cache_read_input_tokens // 0)",
  @sh "cost_usd=\(.cost.total_cost_usd // 0)",
  @sh "duration_ms=\(.cost.total_duration_ms // 0)",
  @sh "quota_5h=\(.rate_limits.five_hour.used_percentage // -1)",
  @sh "quota_7d=\(.rate_limits.seven_day.used_percentage // -1)"
')"

STATUSLINE_DIR_PREFIX="${STATUSLINE_DIR_PREFIX:-/Desarrollo/}"

# Conversation title (custom-title entry left by /rename in the transcript)
conversation_name=""
if [ -f "$transcript_path" ]; then
    conversation_name=$(grep '"type":"custom-title"' "$transcript_path" 2>/dev/null | head -1 | jq -r '.customTitle // empty')
fi

# Context usage
current=$((input_tokens + cache_creation + cache_read))
if [ "$ctx_size" -gt 0 ] 2>/dev/null; then
    pct=$((current * 100 / ctx_size))
else
    pct=0
fi

format_k() {
    if [ "$1" -gt 1000 ] 2>/dev/null; then
        echo "$((($1 + 500) / 1000))K"
    else
        echo "${1:-0}"
    fi
}
current_display=$(format_k "$current")
size_display=$(format_k "$ctx_size")

# Context color: green <40, yellow <70, red ≥70
if [ "$pct" -lt 40 ]; then
    ctx_color="\033[32m"
elif [ "$pct" -lt 70 ]; then
    ctx_color="\033[33m"
else
    ctx_color="\033[31m"
fi

# 10-char progress bar
filled=$((pct / 10))
empty=$((10 - filled))
bar=""
for ((i=0; i<filled; i++)); do bar+="▓"; done
for ((i=0; i<empty; i++)); do bar+="░"; done

# Git info with 5s file cache (avoids spawning git 3–4 times on every render)
git_branch=""
git_dirty=""
if [ -d "$cwd/.git" ] || git -C "$cwd" rev-parse --git-dir &>/dev/null; then
    cache_key=$(echo "$cwd" | md5 -q 2>/dev/null || echo "$cwd" | md5sum | cut -d' ' -f1)
    cache_file="/tmp/.claude-statusline-git-${cache_key}"
    cache_age=999
    if [ -f "$cache_file" ]; then
        cache_age=$(( $(date +%s) - $(stat -f %m "$cache_file" 2>/dev/null || stat -c %Y "$cache_file" 2>/dev/null) ))
    fi

    if [ "$cache_age" -gt 5 ]; then
        git_branch=$(cd "$cwd" && git branch --show-current 2>/dev/null)
        [ -z "$git_branch" ] && git_branch=$(cd "$cwd" && git rev-parse --short HEAD 2>/dev/null)
        git_dirty=""
        staged=$(cd "$cwd" && git diff --cached --numstat 2>/dev/null | wc -l | tr -d ' ')
        modified=$(cd "$cwd" && git diff --numstat 2>/dev/null | wc -l | tr -d ' ')
        untracked=$(cd "$cwd" && git ls-files --others --exclude-standard 2>/dev/null | wc -l | tr -d ' ')
        [ "$staged" -gt 0 ] && git_dirty+=" +${staged}"
        [ "$modified" -gt 0 ] && git_dirty+=" ~${modified}"
        [ "$untracked" -gt 0 ] && git_dirty+=" ?${untracked}"
        echo "${git_branch}|${git_dirty}" > "$cache_file"
    else
        IFS='|' read -r git_branch git_dirty < "$cache_file"
    fi
fi

# Active Claude Code account email — read live, changes on every /login
account_email=""
if [ -f "$HOME/.claude.json" ]; then
    account_email=$(jq -r '.oauthAccount.emailAddress // empty' "$HOME/.claude.json" 2>/dev/null)
fi

# Subscription quota (Pro/Max). -1 means the field is absent — either API-key user
# or no server response has been received yet in this session.
quota_display=""
quota_color=""
quota_max=$(awk -v a="$quota_5h" -v b="$quota_7d" 'BEGIN{print (a>b)?a:b}')
if awk "BEGIN{exit !($quota_max >= 0)}"; then
    q5=$(awk -v x="$quota_5h" 'BEGIN{printf "%d", x+0.5}')
    q7=$(awk -v x="$quota_7d" 'BEGIN{printf "%d", x+0.5}')
    quota_display="5h ${q5}% · 7d ${q7}%"
    if awk "BEGIN{exit !($quota_max < 40)}"; then
        quota_color="\033[32m"
    elif awk "BEGIN{exit !($quota_max < 70)}"; then
        quota_color="\033[33m"
    else
        quota_color="\033[31m"   # approaching /login swap territory
    fi
fi

# Session cost — awk with LC_ALL=C forces POSIX dot decimal.
# Bash's printf builtin silently ignores the LC_ALL=C prefix and fails on
# "0.12" under non-C locales (es_ES, fr_FR, etc.), so we use awk (external).
cost_display=""
if awk "BEGIN{exit !($cost_usd > 0)}" 2>/dev/null; then
    cost_display=$(LC_ALL=C awk -v c="$cost_usd" 'BEGIN{printf "$%.2f", c}')
fi

# Session duration
duration_display=""
if [ "$duration_ms" -gt 0 ] 2>/dev/null; then
    total_secs=$((duration_ms / 1000))
    if [ "$total_secs" -ge 3600 ]; then
        duration_display="$(( total_secs / 3600 ))h$(( (total_secs % 3600) / 60 ))m"
    elif [ "$total_secs" -ge 60 ]; then
        duration_display="$(( total_secs / 60 ))m$(( total_secs % 60 ))s"
    else
        duration_display="${total_secs}s"
    fi
fi

# Assemble
status_parts=()

if [ -n "$account_email" ]; then
    status_parts+=("$(printf '\033[1;33m◉ %s\033[0m' "$account_email")")
fi

if [ -n "$quota_display" ]; then
    status_parts+=("$(printf "${quota_color}%s\033[0m" "$quota_display")")
fi

if [ -n "$conversation_name" ]; then
    status_parts+=("$(printf '\033[1m%s\033[0m' "$conversation_name")")
fi

if [[ "$cwd" == *"$STATUSLINE_DIR_PREFIX"* ]]; then
    dir_name=$(echo "$cwd" | sed "s|.*${STATUSLINE_DIR_PREFIX}||")
else
    dir_name=$(basename "$cwd")
fi
status_parts+=("$(printf '\033[36m%s\033[0m' "$dir_name")")

if [ -n "$git_branch" ]; then
    git_display="⎇ ${git_branch}"
    if [ -n "$git_dirty" ]; then
        git_display+="$(printf '\033[31m%s\033[33m' "$git_dirty")"
    fi
    status_parts+=("$(printf '\033[33m%s\033[0m' "$git_display")")
fi

status_parts+=("$(printf '\033[35m%s\033[0m' "$model_name")")

status_parts+=("$(printf "${ctx_color}${bar} ${pct}%%\033[0m · \033[34m%s/%s\033[0m" "$current_display" "$size_display")")

extras=""
[ -n "$cost_display" ] && extras="$cost_display"
[ -n "$duration_display" ] && { [ -n "$extras" ] && extras+=" · "; extras+="$duration_display"; }
if [ -n "$extras" ]; then
    status_parts+=("$(printf '\033[2m%s\033[0m' "$extras")")
fi

# Join with dim pipe separator
result=""
for i in "${!status_parts[@]}"; do
    if [ $i -eq 0 ]; then
        result="${status_parts[$i]}"
    else
        result="$result $(printf '\033[2m|\033[0m') ${status_parts[$i]}"
    fi
done

echo "$result"
