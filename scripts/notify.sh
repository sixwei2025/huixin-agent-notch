#!/usr/bin/env bash
# 汇芯灵动岛 · AI 状态推送脚本（适配 Claude Code / Codex / Shell 脚本）
# 用法: ~/.huixin-agent-notch/notify.sh <agent> <working|waiting|done|clear> "<消息>" [id]
set -euo pipefail
AGENT="${1:-Claude Code}"
STATE="${2:-waiting}"
DETAIL="${3:-等待确认授权}"
EVENT_ID="${4:-$(echo "$AGENT" | tr '[:upper:] ' '[:lower:]-')}"
DIR="$HOME/.huixin-agent-notch/events"
mkdir -p "$DIR"
FILE="$DIR/${EVENT_ID}.json"
if [ "$STATE" = "clear" ]; then
  rm -f "$FILE"
  exit 0
fi
TS=$(date +%s)
python3 - "$FILE" "$EVENT_ID" "$AGENT" "$STATE" "$DETAIL" "$TS" <<'PY'
import json, sys
path, eid, agent, state, detail, ts = sys.argv[1:]
with open(path, "w", encoding="utf-8") as f:
    json.dump({
        "id": eid,
        "agent": agent,
        "state": state,
        "detail": detail,
        "timestamp": float(ts)
    }, f, ensure_ascii=False, indent=2)
PY
