"""Whether something was put to the operator since they last spoke: prints yes or no.

    python3 -I asked_operator.py <transcript.jsonl> [<transcript.jsonl> ...]

wait.ps1 reads it, so that no worker says it waits on the operator when it has asked them nothing. A question card, a
next-step box with a question, or a message that asks counts. An answer on a card is the operator speaking.
"""
import json
import re
import sys

NOT_THEIRS = re.compile(r"<(cross-session-message|agent-message|task-notification|side-sessions-event|ci-monitor-event)\b")
TAGGED = re.compile(r"<(system-reminder|command-[a-z-]+|local-command-[a-z-]+)\b.*?</\1>", re.S)
HOOK = re.compile(r"\s*(Stop|PreToolUse|PostToolUse|UserPromptSubmit|SubagentStop) hook feedback:")
ASKS = re.compile(r"\?|\bAccept as written\b|\bDECISION \d")


def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(str(b.get("text", "")) for b in content or [] if isinstance(b, dict) and b.get("type") == "text")


def theirs(text):
    return not NOT_THEIRS.search(text) and not HOOK.match(text) and bool(TAGGED.sub(" ", text).strip())


def asked(path):
    put = False
    for line in open(path, encoding="utf-8", errors="replace"):
        if '"assistant"' not in line and '"user"' not in line and '"queued_command"' not in line:
            continue
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if row.get("isMeta") or row.get("isSidechain") or row.get("isCompactSummary"):
            continue
        content = (row.get("message") or {}).get("content") if isinstance(row.get("message"), dict) else None
        if row.get("type") == "assistant":
            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict):
                    continue
                name, given = str(b.get("name", "")), b.get("input") or {}
                if b.get("type") == "tool_use" and (name == "AskUserQuestion" or name.endswith("wrap_up") and str(given.get("ask") or "").strip()):
                    put = True
                elif b.get("type") == "text" and ASKS.search(str(b.get("text", ""))):
                    put = True
        elif row.get("type") == "user":
            result = row.get("toolUseResult")
            if isinstance(result, dict) and result.get("answers") or theirs(text_of(content)):
                put = False
        elif row.get("type") == "attachment":
            a = row.get("attachment") or {}
            origin = a.get("origin")
            who = origin.get("kind") if isinstance(origin, dict) else origin or "human"
            if a.get("type") == "queued_command" and who == "human" and theirs(text_of(a.get("prompt"))):
                put = False
    return put


print("yes" if any(asked(p) for p in sys.argv[1:]) else "no")