#!/bin/bash
# Wire the Herdr desktop app's Claude Code scripts into Claude's user settings (called by install.sh and install-mac.sh,
# which first link claude-ctx.sh and claude-subagents.sh to ~/.local/bin/herdr-claude-*.sh):
#   statusLine                          -> herdr-claude-ctx.sh
#   SubagentStart / SubagentStop        -> herdr-claude-subagents.sh start / stop
#   SessionStart / SessionEnd           -> herdr-claude-subagents.sh clear
# Files: $CLAUDE_CONFIG_DIR/settings.json, ~/.claude/settings.json, ~/.claude-personal/settings.json (each only when its folder exists;
# a missing file starts as {}). Idempotent; other keys and other hooks stay. Our own older entries (any command that runs a
# claude-ctx.sh or claude-subagents.sh, e.g. with an absolute path) are replaced, not duplicated. A statusLine that runs something
# else is left alone with a warning. Needs jq; a file that is not valid JSON is skipped with a warning.
# Usage: claude-hooks-install.sh [--dry-run]
dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
command -v jq >/dev/null 2>&1 || { echo "    warn    claude hooks: jq is missing, Claude settings not changed" >&2; exit 0; }

# The commands as written into the settings: $HOME stays literal (the shell expands it), so the file works for any user.
bin='$HOME/.local/bin'
ctx="$bin/herdr-claude-ctx.sh"
sub="$bin/herdr-claude-subagents.sh"

merge() {
  jq --arg ctx "$ctx" --arg sub "$sub" '
    def ours: test("(^|/)(herdr-)?claude-(ctx|subagents)\\.sh[\"\u0027]?( |$)");
    def add(ev; arg): .hooks[ev] = (
      ((.hooks[ev] // [] | if type == "array" then . else [] end)
        | map(if type == "object" and (.hooks | type) == "array" then .hooks |= map(select(((.command // "") | ours) | not)) else . end)
        | map(select(type != "object" or (.hooks | type) != "array" or (.hooks | length) > 0)))
      + [{hooks: [{type: "command", command: ($sub + " " + arg)}]}]);
    (if (.hooks | type) == "object" then . else .hooks = {} end)
    | add("SubagentStart"; "start") | add("SubagentStop"; "stop")
    | add("SessionStart"; "clear") | add("SessionEnd"; "clear")
    | if (.statusLine.command // "") == "" or ((.statusLine.command // "") | ours)
      then .statusLine = {type: "command", command: $ctx} else . end'
}

seen=""
for dir in "${CLAUDE_CONFIG_DIR:-}" "$HOME/.claude" "$HOME/.claude-personal"; do
  [ -n "$dir" ] && [ -d "$dir" ] || continue
  dir=$(cd "$dir" && pwd -P)
  case "$seen" in *"|$dir|"*) continue ;; esac
  seen="$seen|$dir|"
  f=$dir/settings.json
  if [ -e "$f" ] && [ ! -s "$f" ]; then cur='{}'; elif [ -e "$f" ]; then cur=$(cat "$f"); else cur='{}'; fi
  if ! jq -e 'type == "object"' <<<"$cur" >/dev/null 2>&1; then
    echo "    warn    $f is not a JSON object, skipped" >&2; continue
  fi
  line=$(jq -r '(.statusLine.command // "") as $c | if $c != "" and ($c | test("(^|/)(herdr-)?claude-ctx\\.sh[\"\u0027]?( |$)") | not) then $c else empty end' <<<"$cur")
  [ -n "$line" ] && echo "    warn    $f: statusLine runs '$line', left as it is (the Herdr context bar needs herdr-claude-ctx.sh)" >&2
  new=$(merge <<<"$cur") || { echo "    warn    $f: merge failed, skipped" >&2; continue; }
  if [ -e "$f" ] && [ "$(jq -cS . <<<"$cur")" = "$(jq -cS . <<<"$new")" ]; then echo "    ok      $f"; continue; fi
  if [ "$dry" = 1 ]; then echo "    [dry-run] wire Herdr hooks into $f"; continue; fi
  if [ -L "$f" ]; then   # a linked settings file is written in place, so the link stays
    jq . <<<"$new" >"$f" || { echo "    warn    $f: write failed" >&2; continue; }
  else
    tmp=$(mktemp "$dir/.settings.json.XXXXXX") || continue
    mode=$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f" 2>/dev/null)   # GNU, then BSD: the file keeps its mode
    [[ "$mode" =~ ^[0-7]+$ ]] || mode=644
    chmod "$mode" "$tmp" 2>/dev/null
    if jq . <<<"$new" >"$tmp"; then mv "$tmp" "$f"; else echo "    warn    $f: write failed" >&2; mv "$tmp" "$(mktemp -d)"/; continue; fi
  fi
  echo "    wired   Herdr hooks in $f"
done
exit 0
