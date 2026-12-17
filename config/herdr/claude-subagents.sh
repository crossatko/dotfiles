#!/bin/bash
# Claude Code hook: publish the running in-process subagents (Agent tool, background agents) of this session as the terminal
# label subagents=<id>~<description>~<model>~<start epoch>;... so the Herdr desktop app can list them under the agent.
# Usage: claude-subagents.sh start|stop|clear    (hook JSON on stdin)
#   start -> SubagentStart   stop -> SubagentStop   clear -> SessionStart and SessionEnd
# The installers (install.sh, install-mac.sh) link this to ~/.local/bin/herdr-claude-subagents.sh and wire the hooks into Claude's
# user settings with claude-hooks-install.sh; do not add them by hand.
# Description and model come from agent-<id>.meta.json that Claude Code writes beside the subagent transcript; the hook input
# alone has only the agent id and type. Silent, always exit 0, work done in the background; no-op outside the desktop app.
input=$(cat)
[ -n "${HC_TERMINAL_ID:-}" ] && command -v jq >/dev/null 2>&1 || exit 0
mode=${1:-}
(
  # Fields of the hook input, joined by a unit separator (a field may be empty).
  IFS=$'\x1f' read -r id tp event source atype < <(jq -r '[.agent_id // "", .transcript_path // "", .hook_event_name // "", .source // "", .agent_type // ""] | join("\u001f")' <<<"$input" 2>/dev/null)
  # SessionStart also fires on resume and compact, where running subagents must stay: clear only on a fresh start.
  [ "$mode" = clear ] && [ "$event" = SessionStart ] && [ "$source" != startup ] && [ "$source" != clear ] && [ -n "$source" ] && exit 0
  state=${XDG_RUNTIME_DIR:-/tmp}/herdr-claude-subagents
  mkdir -p "$state" 2>/dev/null
  f=$state/${HC_TERMINAL_ID//[^A-Za-z0-9_.-]/_}.json

  # update FILTER [jq args]: change the state, then publish the label. Called with the lock held.
  update() {
    local filter=$1; shift
    cur=$(cat "$f" 2>/dev/null)
    jq -e 'type == "object"' <<<"$cur" >/dev/null 2>&1 || cur='{}'   # a corrupt state file starts over
    now=$(date +%s)
    cur=$(jq -c "$@" --argjson now "$now" "$filter" <<<"$cur") || return 0
    # Entries older than 6 hours belong to a session that died without a stop.
    cur=$(jq -c --argjson old "$((now - 21600))" 'with_entries(select(.value.t > $old))' <<<"$cur") || return 0
    printf '%s' "$cur" >"$f.tmp.$$" && mv "$f.tmp.$$" "$f"
    val=$(jq -r 'to_entries | map("\(.key[0:8])~\(.value.d | .[0:48])~\(.value.m)~\(.value.t)") | join(";")' <<<"$cur")
    # bounded, so a hanging hc cannot hold the lock for long
    local to=""; command -v timeout >/dev/null 2>&1 && to="timeout 5"
    $to "${HC_BIN:-$HOME/.local/bin/hc}" label "$HC_TERMINAL_ID" "subagents=$val" >/dev/null 2>&1 &
    wait $!   # in the background and waited for, so a TERM is handled at once (its trap gives the lock back)
  }

  # apply FILTER [jq args]: update under a lock, held only for this. flock where it exists (Linux); macOS has none, so a
  # mkdir lock there (atomic), with a timeout and recovery of a lock left behind by a killed hook.
  apply() {
    if [ -z "${HERDR_NO_FLOCK:-}" ] && command -v flock >/dev/null 2>&1; then
      ( flock -w 10 9 || exit 0; update "$@" ) 9>"$f.lock"
    else
      local n=0 d="$f.lockdir" mt
      until mkdir "$d" 2>/dev/null; do
        # A lock older than 20 s (an update takes under 1 s) is stale. Break it by renaming it away: only one waiter wins that.
        mt=$(stat -c %Y "$d" 2>/dev/null || stat -f %m "$d" 2>/dev/null)   # GNU, then BSD
        [[ "$mt" =~ ^[0-9]+$ ]] || mt=""   # the lock may be gone just now (GNU's -f prints a filesystem report)
        if [ -n "$mt" ] && [ $(( $(date +%s) - mt )) -gt 20 ]; then
          mv "$d" "$d.stale.$$.$n" 2>/dev/null && rmdir "$d.stale.$$.$n" 2>/dev/null
        fi
        n=$((n + 1)); [ "$n" -ge 300 ] && return 0   # about 30 s
        sleep 0.1
      done
      trap 'rmdir "$d" 2>/dev/null' EXIT   # a hook killed while it holds the lock gives it back
      trap 'exit 143' TERM; trap 'exit 130' INT
      update "$@"
      trap - EXIT TERM INT
      rmdir "$d" 2>/dev/null
    fi
  }

  case "$mode" in
    start)
      [ -n "$id" ] || exit 0
      # Add the row at once (a stop that comes soon must find it), with the agent type as the name ...
      desc=${atype:-subagent}; desc=${desc//[~;$'\n\r\t']/ }; desc=${desc%"${desc##*[! ]}"}
      apply '.[$id] = {d: $d, m: "", t: $now}' --arg id "$id" --arg d "${desc:-subagent}"
      # ... then look for the meta file (without the lock; it may land a moment after the hook) and fill in the real name.
      meta=""
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        [ -n "$tp" ] && meta="${tp%.jsonl}/subagents/agent-$id.meta.json"
        [ -f "$meta" ] || meta=$(compgen -G "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/*/*/subagents/agent-$id.meta.json" | head -n1)
        [ -f "$meta" ] && break
        sleep 0.3
      done
      [ -f "$meta" ] || exit 0
      mdesc=""; mmodel=""
      IFS=$'\x1f' read -r mdesc mmodel < <(jq -r '[(.description // .agentType // ""), (.model // "")] | map(gsub("[\n\r\t~;]"; " ") | gsub("^ +| +$"; "")) | join("\u001f")' "$meta" 2>/dev/null)
      [ -n "$mdesc" ] || [ -n "$mmodel" ] || exit 0
      # Only while the row still exists: a stop in between has removed it for good.
      apply 'if has($id) then .[$id].d = (if $d != "" then $d else .[$id].d end) | .[$id].m = $m else . end' --arg id "$id" --arg d "$mdesc" --arg m "$mmodel" ;;
    stop)
      [ -n "$id" ] || exit 0
      apply 'del(.[$id])' --arg id "$id" ;;
    clear) apply '{}' ;;
  esac
) >/dev/null 2>&1 &
exit 0
