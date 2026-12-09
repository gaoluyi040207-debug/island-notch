#!/bin/bash
# Feeds synthetic Claude Code hook events to a running Island so every state can be seen.
# Usage: scripts/demo.sh [sessions|approval|question|plan|complete|end]
BRIDGE="$HOME/.island-replica/bin/island-bridge"
send() { printf '%s' "$1" | TERM_PROGRAM=Apple_Terminal "$BRIDGE" --source claude >/dev/null; }

# Tiny transcripts so each demo session shows a different context fill (18%, 62%, 91% of 1M).
DEMO_DIR="$HOME/.island-replica/demo"
transcript() { # name input_tokens cache_read
  mkdir -p "$DEMO_DIR"
  printf '{"type":"assistant","isSidechain":false,"message":{"model":"claude-opus-5-5","usage":{"input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":0,"output_tokens":800}}}\n' "$2" "$3" > "$DEMO_DIR/$1.jsonl"
  printf '%s' "$DEMO_DIR/$1.jsonl"
}

case "${1:-sessions}" in
sessions)
  TA=$(transcript demo-a 2000 177000); TB=$(transcript demo-b 4000 615000); TC=$(transcript demo-c 9000 900000)
  send '{"hook_event_name":"SessionStart","session_id":"demo-a","transcript_path":"'"$TA"'","cwd":"/Users/demo/storefront","model":"claude-opus-5-5"}'
  send '{"hook_event_name":"UserPromptSubmit","session_id":"demo-a","cwd":"/Users/demo/storefront","prompt":"Speed up the image pipeline"}'
  send '{"hook_event_name":"PreToolUse","session_id":"demo-a","cwd":"/Users/demo/storefront","tool_name":"Edit","tool_input":{"file_path":"/Users/demo/storefront/workers/images.ts","old_string":"quality: 100,","new_string":"quality: 82, format: \"avif\","}}'
  send '{"hook_event_name":"SessionStart","session_id":"demo-b","transcript_path":"'"$TB"'","cwd":"/Users/demo/pricing-api","model":"claude-opus-5-5"}'
  send '{"hook_event_name":"UserPromptSubmit","session_id":"demo-b","cwd":"/Users/demo/pricing-api","prompt":"Tighten the webhook retries"}'
  send '{"hook_event_name":"PreToolUse","session_id":"demo-b","cwd":"/Users/demo/pricing-api","tool_name":"TodoWrite","tool_input":{"todos":[{"content":"Audit retry policy","status":"completed"},{"content":"Add exponential backoff","status":"in_progress"},{"content":"Add regression coverage","status":"pending"}]}}'
  send '{"hook_event_name":"PreToolUse","session_id":"demo-b","cwd":"/Users/demo/pricing-api","tool_name":"Read","tool_input":{"file_path":"/Users/demo/pricing-api/src/webhooks/retry.ts"}}'
  send '{"hook_event_name":"SessionStart","session_id":"demo-c","transcript_path":"'"$TC"'","cwd":"/Users/demo/dashboard","model":"claude-opus-5-5"}'
  send '{"hook_event_name":"UserPromptSubmit","session_id":"demo-c","cwd":"/Users/demo/dashboard","prompt":"Add dark mode to the dashboard"}'
  ;;
approval)
  printf '%s' '{"hook_event_name":"PermissionRequest","session_id":"demo-c","cwd":"/Users/demo/dashboard","tool_name":"Edit","tool_input":{"file_path":"/Users/demo/dashboard/src/styles/theme.css","old_string":"  --bg: #fff;","new_string":"  --bg: light-dark(#fff, #151518);"}}' \
    | TERM_PROGRAM=Apple_Terminal "$BRIDGE" --source claude
  ;;
bash)
  printf '%s' '{"hook_event_name":"PermissionRequest","session_id":"demo-a","cwd":"/Users/demo/storefront","tool_name":"Bash","tool_input":{"command":"npm run build && npm test","description":"Build and run the test suite"}}' \
    | TERM_PROGRAM=Apple_Terminal "$BRIDGE" --source claude
  ;;
question)
  printf '%s' '{"hook_event_name":"PermissionRequest","session_id":"demo-c","cwd":"/Users/demo/dashboard","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which theme should be the default?","header":"Theme","multiSelect":false,"options":[{"label":"System","description":"Follow macOS"},{"label":"Dark","description":"Always dark"},{"label":"Light","description":"Always light"}]}]}}' \
    | TERM_PROGRAM=Apple_Terminal "$BRIDGE" --source claude
  ;;
plan)
  printf '%s' '{"hook_event_name":"PermissionRequest","session_id":"demo-a","cwd":"/Users/demo/storefront","tool_name":"ExitPlanMode","tool_input":{"plan":"## Plan\n- Switch encoder to **AVIF** at quality 82\n- Cache resized variants in `/tmp/img`\n- Add a benchmark to CI"}}' \
    | TERM_PROGRAM=Apple_Terminal "$BRIDGE" --source claude
  ;;
complete)
  send '{"hook_event_name":"Stop","session_id":"demo-c","cwd":"/Users/demo/dashboard","last_assistant_message":"Dark mode is live.\n\n- Theme tokens moved to CSS variables\n- `prefers-color-scheme` respected\n- 3 components updated, tests green"}'
  ;;
end)
  for s in demo-a demo-b demo-c; do send "{\"hook_event_name\":\"SessionEnd\",\"session_id\":\"$s\",\"cwd\":\"/tmp\"}"; done
  ;;
esac
