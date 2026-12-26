"""Holds the architect's chat until all eight architecture steps have run, each with its own evidence.

The steps are the operator's architecture rules (STEPS below, and "Architecture steps" in the Definition of Workflow). Each
is checked on its own, by its own agent. They are asked for in three places: for every request the architect answers, for a
proposal (arch.ps1 -Checked and -Integrated), and for finished code (arch.ps1 -Reviewed).

One script for three hooks, wired by sync-to-repo.ps1. Each reads the hook payload on stdin:
  UserPromptSubmit  tells the architect that the steps must run
  PreToolUse        while a step is missing, refuses every tool except reading and starting the steps (exit 2)
  Stop              while a step is missing, refuses to end the turn, unless the rest are running (exit 2)

Whether a step is complete is worked out from what the harness recorded, never from what the architect says or writes:
  - it was started after the request, with the one fixed prompt, so the architect cannot steer it;
  - its brief is the text this script wrote, holding the request word for word;
  - its first report gives a result and evidence, and every file and line it cites was opened in its own transcript.
A chat is the architect's when its title starts with ARCHITECT, and stays so when renamed. "architect": false in
workflow.json turns this off.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(os.environ.get("NKDA_GATE_ROOT") or Path(__file__).resolve().parents[4])
GATE = ".specify/manager/arch-gate"
PROMPT = "Read {path} and do exactly what it says."
# Used while held: reading, the check itself, the plan, and naming the chat. Everything else reaches someone or changes something.
FREE = re.compile(r"^(Read|Grep|Glob|ToolSearch|TaskStop|Skill|mcp__ccd_turn__update_plan|mcp__ccd_session_mgmt__set_session_title)$")
# A bare yes adds nothing to check: the check of the request before it stands.
BARE = re.compile(r"^\W*(approved?|yes|yep|ok|okay|agreed|go|go ahead|do it|thanks|thank you)\W*$", re.I)
STEPS = [
    ("Screaming", "Folders, modules and names say what the business does.",
     "every folder, module and name touched, and the term in the lexicon that each one matches"),
    ("Hexagonal", "The core depends on no infrastructure. Storage, web, API, MCP and outside services are adapters behind ports the core owns.",
     "what the core code touched references, and the port and adapter of each outside service"),
    ("Modular monolith", "Each module owns its data, and others reach it only through its contract.",
     "every call and data read between modules, and the contract each one goes through"),
    ("API and MCP", "The API and the MCP tools are adapters over the same use cases, with the same names.",
     "the API operation and the MCP tool of each use case touched, side by side"),
    ("Everything is in the docs", "Systems, seams, interactions, data contracts, storage locations, authentication and access are all written in the architecture docs.",
     "the line of the docs for each one touched, next to the code it describes"),
    ("One architecture", "There are no contradictions and no duplicate names.",
     "each name and fact touched, and the one place that defines it"),
    ("Docs come first", "An approved change is written into the docs as if it had always been there, and the code is then fixed to match.",
     "each place where the docs and the code differ, or the lines that show they agree"),
    ("Only needed dependencies", "Each page, API call and MCP tool loads only what it uses.",
     "everything each page, API call and MCP tool touched loads, followed from its entry point to storage, and where each thing is used"),
]

# The agents whose reports have reached the architect: it cannot answer from a report it has not read.
DELIVERED = set()


def lines_of(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        yield from f


def parse(line):
    try:
        row = json.loads(line)
        return row if isinstance(row, dict) else {}
    except ValueError:
        return {}


def blocks(row):
    message = row.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    if isinstance(content, str):
        return [{"type": "text", "text": content}]
    return [b for b in content or [] if isinstance(b, dict)]


def config():
    try:
        return json.loads((ROOT / ".specify/memory/workflow.json").read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        return None


def is_architect(call):
    sid = re.sub(r"[^\w-]", "", str(call.get("session_id") or ""))
    marker = ROOT / GATE / f"{sid}.architect"
    if sid and marker.exists():
        return True
    title = str(call.get("session_title") or "")
    transcript = call.get("transcript_path")
    if not title and transcript and os.path.exists(transcript):
        # The title is written again as the chat goes on, so it is almost always near the end.
        with open(transcript, "rb") as f:
            size = f.seek(0, 2)
            f.seek(max(0, size - 400_000))
            found = re.findall(rb'"customTitle":"((?:[^"\\]|\\.)*)"', f.read())
            if not found and size > 400_000:
                f.seek(0)
                found = re.findall(rb'"customTitle":"((?:[^"\\]|\\.)*)"', f.read())
        title = found[-1].decode("utf-8", "replace") if found else ""
    if not re.match(r"\s*ARCHITECT\b", title):
        return False
    if sid:
        folder()
        marker.touch()
    return True


def folder():
    """The gate's own folder, never committed."""
    (ROOT / GATE).mkdir(parents=True, exist_ok=True)
    ignore = ROOT / GATE / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")


def is_request(text):
    """The operator's words, or another session's message. Not a notice that background work has ended."""
    start = text.lstrip()
    if start.startswith(("<command-", "<local-command")):
        # A slash command is a request only when something was typed after it.
        return bool(re.search(r"<command-args>\s*[^<\s]", start))
    if start.startswith(("<task-notification", "<agent-message", "[Request interrupted")):
        return False
    return not (start.startswith("Another ") and "<agent-message from=" in start[:400])


def read_chat(path):
    """The requests, the checks started and the arch.ps1 moves, each with its place in the transcript."""
    requests, agents, moves = [], [], []
    DELIVERED.clear()
    for n, line in enumerate(lines_of(path)):
        if '"type":"queue-operation"' in line:
            continue  # queued, not yet read by the architect
        if "<task-id>" in line or "<agent-message from=" in line:
            DELIVERED.update(re.findall(r'(?:<task-id>|<agent-message from=\\")(\w+)', line))
        if '"tool_result"' in line and "agent launched" not in line:
            DELIVERED.update(re.findall(r'"tool_use_id":"([\w-]+)"', line))
        if '"queued_command"' in line:
            row = parse(line)
            a = row.get("attachment")
            if isinstance(a, dict) and a.get("type") == "queued_command":
                p = a.get("prompt")
                text = p if isinstance(p, str) else "\n".join(str(b.get("text", "")) for b in p or [] if isinstance(b, dict))
                if text.strip() and is_request(text):
                    requests.append((n, str(row.get("uuid") or n), text))
        elif '"type":"user"' in line and '"tool_result"' not in line:
            row = parse(line)
            if row.get("type") != "user" or row.get("isMeta") or row.get("isSidechain") or row.get("isCompactSummary") or row.get("rowSource") == "harness":
                continue
            text = "\n".join(str(b.get("text", "")) for b in blocks(row) if b.get("type") == "text")
            if text.strip() and is_request(text) and "hook feedback:" not in text[:60]:
                requests.append((n, str(row.get("uuid") or n), text))
        elif '"tool_use"' in line and ('"Agent"' in line or '"Task"' in line or "arch.ps1" in line):
            for b in blocks(parse(line)):
                if b.get("type") != "tool_use":
                    continue
                i = b.get("input") or {}
                if b.get("name") in ("Agent", "Task"):
                    agents.append((n, b.get("id"), str(i.get("prompt", "")).strip()))
                elif "arch.ps1" in str(i.get("command", "")):
                    moves.append((n, str(i["command"])))
    return requests, agents, moves


def same(a, b):
    return a.replace("\r\n", "\n").strip() == b.replace("\r\n", "\n").strip()


def brief(step, body):
    name, rule, evidence = STEPS[step]
    others = "; ".join(f"{s[0]}: {s[1]}" for i, s in enumerate(STEPS) if i != step)
    return f"""# Architecture step {step + 1} of {len(STEPS)}: {name}

You check one architecture rule. Judge from the code and the architecture docs, not from what anyone says about them.

**The rule.** {rule}

**The evidence.** Show {evidence}.

**Judge only this rule.** Another agent checks each of the others. Something that breaks one of them and not this one is a note here, never a broken line. If this rule has nothing to judge in the parts touched, it is not affected. The others: {others}

{body}

1. Read what the architecture docs under `{docs_root()}` say about the parts touched, and this repo's own rules for this one in `.specify/memory/constitution.md` where it has them.
2. Find every part touched. Open its code with the Read tool. Search results are not evidence.
3. Write one line of evidence for each part. If something is wrong or slow, find the cause in the code. A proposal that only reduces the effect of a fault, and leaves its cause, breaks the rule.

Change no file.

Report in exactly this form. Every holds and broken line cites at least one file and line that you opened with the Read tool. When the result is not affected, at least one note does, showing what you looked at:

Result: <holds, broken or not affected>
Reason: <one sentence>
Evidence:
- holds: <path>:<line> <what it shows>
- broken: <path>:<line> <what is wrong, and its cause>
- note: <anything else, such as something that does not exist and what you searched for, or a fault that belongs to another step>
"""

def docs_root():
    c = config() or {}
    return str(c.get("docsRoot") or c.get("specRoot") or "docs/specs").strip().strip("/").replace("\\", "/")


def put(rel, text):
    path = ROOT / rel
    if not path.exists() or not same(path.read_text(encoding="utf-8"), text):
        folder()
        path.write_text(text, encoding="utf-8")


def report_of(transcript, tool_id):
    """The check's own transcript: None while it runs, else its first report and the files it opened before it."""
    folder = Path(re.sub(r"\.jsonl$", "", str(transcript))) / "subagents"
    for meta in folder.glob("*.meta.json"):
        info = parse(meta.read_text(encoding="utf-8", errors="replace"))
        if info.get("toolUseId") != tool_id:
            continue
        log = Path(str(meta).replace(".meta.json", ".jsonl"))
        if not log.exists() or not DELIVERED & {tool_id, log.stem.removeprefix("agent-")}:
            return None
        asked, opened, last = {}, [], ""
        for line in lines_of(log):
            for b in blocks(parse(line)) if '"tool_use' in line or '"assistant"' in line else []:
                if b.get("type") == "tool_use" and b.get("name") == "Read":
                    asked[b.get("id")] = str((b.get("input") or {}).get("file_path", "")).replace("\\", "/")
                elif b.get("type") == "tool_use" and b.get("name") == "SubagentHandback":
                    return str((b.get("input") or {}).get("message", "")), opened
                elif b.get("type") == "tool_result" and b.get("tool_use_id") in asked and not b.get("is_error"):
                    opened.append(asked[b["tool_use_id"]])
                elif b.get("type") == "text" and '"type":"assistant"' in line:
                    last = b.get("text", "")
        return (last, opened) if info.get("finished") and last else None
    return None


# A step is run at most this many times for one request: after that the operator is told why it cannot be completed.
TRIES = 3
CITED = re.compile(r"((?:[A-Za-z]:)?[\w./\\@+-]*\w\.\w+):(\d+)")


def evidence_of(report):
    text = re.sub(r"[*`#]", "", report)
    result = re.search(r"(?im)^\s*Result\s*:\s*(holds|broken|not affected)\b", text)
    reason = re.search(r"(?im)^\s*Reason\s*:\s*(\S.*)$", text)
    part = re.search(r"(?ims)^\s*Evidence\s*:(.*)\Z", text)
    every = re.findall(r"(?m)^\s*[-+]\s+(\S.*)$", part.group(1)) if part else []
    rows = [r for r in every if re.match(r"(?i)(holds|broken)\b", r)]
    # One broken line breaks the rule, whatever the result above it says.
    said = result.group(1).lower() if result else ""
    if said and any(re.match(r"(?i)broken\b", r) for r in rows):
        said = "broken"
    # A step with nothing to judge shows what it looked at, in notes.
    if said == "not affected":
        rows += [r for r in every if r not in rows and CITED.search(r)]
    return said, (reason.group(1).strip() if reason else ""), rows


def broken_in(report):
    return [re.sub(r"(?i)^broken\s*:\s*", "", r) for r in evidence_of(report)[2] if re.match(r"(?i)broken\b", r)]


def problem(report, opened):
    """Why this report does not complete its step, or None."""
    result, reason, rows = evidence_of(report)
    if not result:
        return "its report has no 'Result: holds, broken or not affected'"
    if not reason:
        return "its report gives no 'Reason:'"
    if not rows:
        return "its report has no evidence"
    bare = [r for r in rows if not CITED.search(r)]
    if bare:
        return f"a line of its evidence names no file and line: {bare[0][:120]}"
    if result == "broken" and not broken_in(report):
        return "it says broken, but no line of its evidence shows it"
    low = {o.lower(): o for o in opened}
    for name, line in (c for r in rows for c in CITED.findall(r)):
        want = name.replace("\\", "/").lower().removeprefix("./")
        hit = next((o for o in low if o == want or o.endswith("/" + want)), None)
        if not hit:
            return f"it cites a file it never opened: {name}"
        real = Path(low[hit])
        if real.exists() and int(line) > sum(1 for _ in lines_of(real)):
            return f"it cites a line that is not there: {name}:{line}"
    if result == "not affected":
        return None
    docs = f"/{docs_root().lower()}/"
    if not any(docs in o for o in low):
        return f"it opened no architecture doc under {docs_root()}"
    product = [str(p).strip("/").replace("\\", "/").lower() for p in (config() or {}).get("productPaths") or []]
    if product:
        code = any(f"/{p}/" in o for p in product for o in low)
    else:
        code = any(docs not in o and "/.specify/" not in o and not o.endswith(".md") for o in low)
    return None if code else "it opened no code"

def judge(transcript, agents, since, rel, text):
    """The step as started with the fixed prompt since then: ('pass', report), ('running', '') or ('none', why)."""
    prompt = PROMPT.format(path=rel)
    started = [a for a in agents if a[0] > since and a[2] == prompt]
    if not started:
        return "none", "it has not been started"
    path = ROOT / rel
    if not path.exists() or not same(path.read_text(encoding="utf-8"), text):
        return "none", "its brief was changed"
    # The first complete report stands: running a step again never replaces a result the architect did not like.
    why = None
    for a in started:
        got = report_of(transcript, a[1])
        why = problem(*got) if got else None
        if got and not why:
            return "pass", got[0]
    if any(report_of(transcript, a[1]) is None for a in started[-1:]):
        return "running", ""
    return ("stuck" if len(started) >= TRIES else "none"), why


def rel_of(key, step):
    return f"{GATE}/{key}-{step + 1}.md"


class Steps:
    """The eight steps for one request, proposal or work item: which are complete, running or missing."""

    def __init__(self, transcript, agents, since, key, body):
        self.key, self.body, self.reports, self.running, self.missing, self.stuck = key, body, {}, [], {}, {}
        for i in range(len(STEPS)):
            verdict, detail = judge(transcript, agents, since, rel_of(key, i), brief(i, body))  # pass, running, none or stuck
            if verdict == "pass":
                self.reports[i] = detail
            elif verdict == "running":
                self.running.append(i)
            elif verdict == "stuck":
                self.stuck[i] = detail
            else:
                self.missing[i] = detail

    def write(self):
        for i in self.missing:
            put(rel_of(self.key, i), brief(i, self.body))

    @property
    def complete(self):
        return len(self.reports) == len(STEPS)

    def stuck_text(self):
        return "; ".join(f"{STEPS[i][0]}: {w}" for i, w in self.stuck.items())

    def broken(self):
        return {i: broken_in(r) for i, r in self.reports.items() if broken_in(r)}

    def why(self):
        if self.stuck and not self.missing and not self.running:
            return "these architecture steps gave no usable evidence in " + str(TRIES) + " runs, so nothing can go ahead: " + self.stuck_text() + ". Tell the operator which steps and why, and end your turn."
        if not self.missing:
            return "these architecture steps are still running: " + ", ".join(STEPS[i][0] for i in self.running) + ". End your turn; you are woken when they report."
        self.write()
        todo = "\n".join(f"- {i + 1}. {STEPS[i][0]}: {why}. Prompt: {PROMPT.format(path=rel_of(self.key, i))}" for i, why in self.missing.items())
        return f"{len(self.missing)} of the {len(STEPS)} architecture steps are not complete. Start each one now with the Agent tool, all in one message, its prompt exactly as given with nothing added:\n{todo}"

    def report(self):
        """Every step's result and evidence, for the files arch.ps1 reads."""
        out = []
        for i, r in sorted(self.reports.items()):
            result, reason, rows = evidence_of(r)
            out += [f"## {i + 1}. {STEPS[i][0]}: {result}", "", reason, ""] + [f"- {x}" for x in rows if not re.match(r"(?i)broken\b", x)] + [""]
        return out


def quote(text):
    return "\n".join("> " + x for x in text.strip().splitlines())


def request_steps(transcript, requests, agents):
    """The request the architect is answering, with the bare yeses after it left out."""
    asked = [r for r in requests if not BARE.match(r[2])]
    if not asked:
        return None
    n, uid, text = asked[-1]
    return Steps(transcript, agents, n, hashlib.sha256(uid.encode()).hexdigest()[:12], f"The request, word for word:\n\n{quote(text)}")

def pending(call):
    return ROOT / GATE / (re.sub(r"[^\w-]", "", str(call.get("session_id") or "none")) + ".pending")


def state(call):
    """The steps for the request being answered, or why they cannot be read. Both None: there is no request yet."""
    transcript = call.get("transcript_path")
    if not transcript or not os.path.exists(transcript):
        return None, "there is no transcript to check, so this is held."
    # The newest prompt may not be in the transcript yet: until it is, nothing passes on the steps of the one before it.
    late = pending(call)
    if late.exists():
        wanted = late.read_text(encoding="utf-8")
        if not any(wanted in line for line in lines_of(transcript)):
            return None, "the request has not been recorded yet; try again."
        late.unlink(missing_ok=True)
    requests, agents, _ = read_chat(transcript)
    return request_steps(transcript, requests, agents), None

def refuse(text):
    sys.stderr.write("architecture gate: " + text + "\n")
    return 2


MOVE = re.compile(r"-(Che\w*|In\w*|Rev\w*)", re.I)  # PowerShell takes a shortened name too


def board():
    path = ROOT / ".specify/manager/board-state.json"
    return parse(path.read_text(encoding="utf-8-sig").replace("\n", " ")) if path.exists() else {}


def proposal_body(rid):
    a = (board().get("archs") or {}).get(rid) or {}
    return (f"Check the proposal for architecture request {rid}, for item #{a.get('item', '?')}: {a.get('what', '')}\n\n"
            f"The proposal is the artifact `{a.get('artifact', '')}` on that item's issue. Read it with `gh issue artifact view`. "
            f"The parts it names: {', '.join(a.get('parts') or [])}. If its text is already in the architecture docs, check it there.")


def worktree_of(item):
    """The worktree where a work item is built, and its commit."""
    out = subprocess.run(["git", "-C", str(ROOT), "worktree", "list", "--porcelain"], capture_output=True, text=True, encoding="utf-8").stdout
    for m in re.finditer(r"(?m)^worktree (.+)\r?\nHEAD (\w+)", out):
        current = Path(m.group(1).strip()) / ".specify/items/current.json"
        if current.exists() and str(json.loads(current.read_text(encoding="utf-8-sig")).get("number")) == item:
            return Path(m.group(1).strip()), m.group(2)
    return None, None


def done_body(item, tree, head):
    return (f"Check the finished code of work item #{item}, at commit {head} in the worktree `{tree.as_posix()}`.\n\n"
            f"The change is `git -C \"{tree.as_posix()}\" diff origin/main...{head}`. Its brief is issue #{item}. Open the changed files in that worktree. "
            "Something that was already so on main before this change is not a finding.")


def arch_move(call, command):
    """arch.ps1 -Checked, -Integrated and -Reviewed each need all eight steps, for that proposal or that commit."""
    move = MOVE.search(command)
    if "arch.ps1" not in command or not move:
        return None
    kind = move.group(1).lower()
    transcript = call["transcript_path"]
    _, agents, moves = read_chat(transcript)
    if kind.startswith("rev"):
        ident = re.search(r"-Item[\s:='\"#]+(\d+)", command, re.I)
        if not ident:
            return "name the work item: -Reviewed -Item <number>"
        item = ident.group(1)
        tree, head = worktree_of(item)
        if not tree:
            return f"no worktree here is building #{item}"
        steps = Steps(transcript, agents, -1, f"done-{item}-{head[:10]}", done_body(item, tree, head))
        if not steps.complete:
            return f"#{item} at {head[:7]}: {steps.why()}"
        found = [f"- **blocker** {STEPS[i][0]}: {x}" for i, rows in steps.broken().items() for x in rows]
        target, tail = tree / f".specify/reviews/arch-review-{item}.md", ["", f"Open blockers: {len(found)}", "Minor findings: 0"]
    else:
        ident = re.search(r"-Id[\s:='\"]+(\d+)", command, re.I)
        if not ident:
            return "name the request as a plain number: -Id <number>"
        rid = ident.group(1)
        after = "Drafted" if kind.startswith("che") else "Approved"
        since = max([m[0] for m in moves if re.search(rf"-{after}\b", m[1], re.I) and re.search(rf"-Id[\s:='\"]+{rid}\b", m[1], re.I)], default=-1)
        steps = Steps(transcript, agents, since, f"request-{rid}", proposal_body(rid))
        if not steps.complete:
            return f"request {rid}, since it was {after.lower()}: {steps.why()}"
        found = [f"- {STEPS[i][0]}: {x}" for i, rows in steps.broken().items() for x in rows]
        target, tail = ROOT / f".specify/reviews/arch-check-{rid}.md", ["", f"Open findings: {len(found)}"]
    # The file arch.ps1 reads is made from the steps' own reports, never one the architect wrote.
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("\n".join(steps.report() + ["## Broken", ""] + (found or ["None."]) + tail) + "\n", encoding="utf-8")
    return None


def is_step(call, prompt):
    """Whether this is the fixed prompt of a step for a proposal or a work item. Writes its brief."""
    m = re.fullmatch(re.escape(PROMPT.format(path=f"{GATE}/@.md")).replace("@", r"(request|done)-(\d+)(?:-(\w{10}))?-([1-8])"), prompt)
    if not m:
        return False
    kind, num, commit, step = m.group(1), m.group(2), m.group(3), int(m.group(4)) - 1
    if kind == "request":
        put(rel_of(f"request-{num}", step), brief(step, proposal_body(num)))
        return not commit
    tree, head = worktree_of(num)
    if not tree or head[:10] != commit:
        return False
    put(rel_of(f"done-{num}-{commit}", step), brief(step, done_body(num, tree, head)))
    return True

def main():
    raw = sys.stdin.buffer.read().decode("utf-8", "replace")
    call = parse(raw)
    event = call.get("hook_event_name") or (sys.argv[1] if len(sys.argv) > 1 else "")
    c = config()
    if c is None or c.get("architect") is False:
        return 0
    command = str((call.get("tool_input") or {}).get("command", "")) if call.get("tool_name") in ("PowerShell", "Bash") else ""
    if not is_architect(call):
        # These moves record the eight steps, which only the architect's chat runs.
        if event == "PreToolUse" and re.search(r"(?<!\w)arch\.ps1\b[^|;&\r\n]*\s" + MOVE.pattern, command, re.I):
            return refuse("arch.ps1 -Checked, -Integrated and -Reviewed are run only in the architect's chat, after its eight steps.")
        return 0
    try:
        return hold(call, event, command)
    except Exception as e:  # the architect's chat stays held when the gate itself fails
        return refuse(f"it could not be checked ({type(e).__name__}: {e}), so this is held.")


def hold(call, event, command):
    tool = str(call.get("tool_name") or "")
    if event == "UserPromptSubmit":
        asked = str(call.get("prompt") or "")
        if not is_request(asked) or BARE.match(asked):
            return 0
        if call.get("prompt_id"):
            folder()
            pending(call).write_text(str(call["prompt_id"]), encoding="utf-8")
        sys.stdout.write(f"Before you answer or act, the {len(STEPS)} architecture steps must run for this request: {', '.join(s[0] for s in STEPS)}. "
                         "Until each has its evidence, you cannot end your turn and your other tools are refused; the first refusal gives the exact prompts.\n")
        return 0
    if call.get("agent_id"):
        # A step's own calls are free, except to move a proposal or a review on for the architect.
        why = arch_move(call, command) if event == "PreToolUse" else None
        return refuse(why) if why else 0
    if event == "PreToolUse" and FREE.match(tool):
        return 0
    steps, why = state(call)
    if why:
        return refuse(why)
    if event == "PreToolUse":
        if tool in ("Agent", "Task"):
            prompt = str((call.get("tool_input") or {}).get("prompt", "")).strip()
            if is_step(call, prompt) or (steps and any(prompt == PROMPT.format(path=rel_of(steps.key, i)) for i in range(len(STEPS)) if i not in steps.stuck)):
                if steps:
                    steps.write()
                return 0
        if steps and not steps.complete:
            return refuse(steps.why())
        why = arch_move(call, command)
        return refuse(why) if why else 0
    if event == "Stop" and steps:
        if steps.missing:
            return refuse("you cannot answer yet. " + steps.why())
        if steps.stuck and not steps.running:
            silent = [STEPS[i][0] for i in steps.stuck if STEPS[i][0].lower() not in str(call.get("last_assistant_message") or "").lower()]
            return refuse(steps.why()) if silent else 0
        if steps.complete and "last_assistant_message" in call:
            # The operator is told of every rule that is broken, once for each request.
            told = ROOT / GATE / f"{steps.key}.told"
            silent = [STEPS[i][0] for i in steps.broken() if STEPS[i][0].lower() not in str(call["last_assistant_message"] or "").lower()]
            if silent and not told.exists():
                return refuse("your answer does not name these broken architecture rules, with what is wrong: " + ", ".join(silent))
            told.touch()
    return 0


if __name__ == "__main__":
    sys.exit(main())
