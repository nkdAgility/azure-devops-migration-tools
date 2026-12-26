"""What a chat has running in the background now: one line per subagent or command it started that has not finished.

    python3 -I background_runs.py <transcript.jsonl>

wait.ps1 reads it, so that no worker says a review or a run of its own is under way when none is. A start is the app's own
record of it (toolUseResult), never the text; a finish is the app's notice, or a stop. A message to a finished subagent
starts it again. wake.ps1 only watches a wait, so it is not a run.
"""
import json
import re
import sys

calls, running, names, known = {}, {}, {}, {}
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    if not any(k in line for k in ("tool_use", "task-id", "backgroundTaskId", "agentId")):
        continue
    try:
        row = json.loads(line)
    except ValueError:
        continue
    message = row.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    blocks = [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []
    if row.get("type") == "assistant":
        for b in blocks:
            if b.get("type") != "tool_use":
                continue
            given = b.get("input") or {}
            calls[b.get("id")] = given
            if b.get("name") == "TaskStop":
                running.pop(given.get("task_id"), None)
            elif b.get("name") == "SendMessage":
                to = names.get(given.get("to"), given.get("to"))
                if to in known:
                    running[to] = known[to]
        continue
    result = row.get("toolUseResult")
    if row.get("type") == "user" and isinstance(result, dict):
        ident = result.get("backgroundTaskId") or (result.get("agentId") if result.get("isAsync") else None)
        if ident:
            given = next((calls.get(b.get("tool_use_id")) for b in blocks if b.get("type") == "tool_result"), None) or {}
            if "wake.ps1" not in str(given.get("command", "")):
                running[ident] = str(given.get("description") or given.get("command") or ident)
            if result.get("agentId"):
                known[ident] = running[ident]
                names[given.get("name")] = ident
            continue
    if row.get("type") in ("user", "queue-operation", "attachment"):
        for ident in re.findall(r"<task-notification>\s*<task-id>(\w+)</task-id>", json.dumps(row).replace("\\n", "\n")):
            running.pop(ident, None)
for what in running.values():
    print(" ".join(what.split())[:120])
