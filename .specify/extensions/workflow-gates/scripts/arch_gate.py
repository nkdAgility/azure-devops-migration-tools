"""Holds architecture work until all eight architecture steps have run on it, each with its own evidence.

The steps are the operator's architecture rules (STEPS below, and "Architecture steps" in the Definition of Workflow). Each
is checked on its own, by its own agent. They are asked for in two places: for a proposal (arch.ps1 -Checked and
-Integrated), in the architect's chat, and for finished code (arch.ps1 -Reviewed), in the chat of the worker who built it.
No conversation is held.

A PreToolUse hook, wired by sync-to-repo.ps1. It reads the hook payload on stdin, and refuses with exit 2.

Whether a step is complete is worked out from what the harness recorded, never from what the architect says or writes:
  - it was started after the proposal was drafted or approved, or after a commit that corrected the docs, with the one fixed prompt, so the architect cannot steer it;
  - its brief is the text this script wrote;
  - its first report gives a result and evidence, and the files and lines it cites were opened in its own transcript.
A chat is the architect's when its title starts with ARCHITECT, and stays so when renamed. "architect": false in
workflow.json turns this off.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import item_parts  # noqa: E402

HOME = Path(os.environ.get("NKDA_GATE_ROOT") or Path(__file__).resolve().parents[4])
ROOT = HOME  # the checkout the chat works in, set by main(): the app starts this from the main checkout, for every worktree
GATE = ".specify/manager/arch-gate"
PROMPT = "Read {path} and do exactly what it says."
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
    ("Only needed dependencies", "Each page, API call and MCP tool loads only what it uses. A change breaks this rule when it adds loading that isn't used, or makes existing unused loading worse. Unused loading that this item caused is a finding, even when it is already on main. Any other unused loading already on main is a note, and goes to the item that fixes slow loading.",
     "everything each page, API call and MCP tool touched loads, followed from its entry point to storage, and where each thing is used"),
]

# The agents whose reports have reached the architect: it cannot answer from a report it has not read.
DELIVERED = {}  # the row of the chat where each arrived


def lines_of(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        yield from f


def parse(line):
    try:
        row = json.loads(line)
        return row if isinstance(row, dict) else {}
    except ValueError:
        return {}


def when(row):
    """The time of a row of the chat, or 0 where it has none."""
    try:
        return datetime.fromisoformat(str(row.get("timestamp")).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0


def blocks(row):
    message = row.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    if isinstance(content, str):
        return [{"type": "text", "text": content}]
    return [b for b in content or [] if isinstance(b, dict)]


def checkout_of(call):
    """The checkout the chat works in, when it is one of this repository's worktrees. Otherwise the one this script is in."""
    def ask(folder, *what):
        got = subprocess.run(["git", "-C", str(folder), "rev-parse", "--path-format=absolute", *what], capture_output=True, text=True, encoding="utf-8")
        return got.stdout.strip().splitlines() if got.returncode == 0 else []
    cwd = str(call.get("cwd") or "")
    there = ask(cwd, "--show-toplevel", "--git-common-dir") if cwd and os.path.isdir(cwd) else []
    here = ask(HOME, "--git-common-dir")
    return Path(there[0]) if len(there) == 2 and here and os.path.samefile(there[1], here[0]) else HOME


def config():
    try:
        return json.loads((ROOT / ".specify/memory/workflow.json").read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        return None


def is_architect(call):
    sid = re.sub(r"[^\w-]", "", str(call.get("session_id") or ""))
    marker = HOME / GATE / f"{sid}.architect"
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
        folder(HOME)
        marker.touch()
    return True


def folder(root=None):
    """The gate's own folder, never committed."""
    root = root or ROOT
    (root / GATE).mkdir(parents=True, exist_ok=True)
    ignore = root / GATE / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")


def is_operator(text):
    """The operator's words: not a notice, and not another session's or agent's message."""
    start = text.lstrip()
    if start.startswith(("<task-notification", "<agent-message", "<cross-session-message", "<command-", "<local-command", "[Request interrupted")):
        return False
    if "hook feedback:" in start[:60]:
        return False
    return not (start.startswith("Another ") and re.search(r"<(agent|cross-session)-message from", start[:400]))


# The time of a row of the chat, after its own id: one inside a message is not it.
STAMP = re.compile(r'"uuid":"[\w-]+","timestamp":"([^"]+)"')


def read_chat(path):
    """The checks started, the arch.ps1 moves, and where the operator last spoke, each by its place in the transcript.

    The rows of the chat itself come first. The app also keeps copies of what it sent to the model, which repeat them, and
    sometimes writes only the copy: that one counts where no row has it."""
    agents, moves, spoke, seen, copies, times = [], [], -1, set(), {}, []
    DELIVERED.clear()
    for n, line in enumerate(lines_of(path)):
        if '"type":"queue-operation"' in line:
            continue  # queued, not yet read by the architect
        if (stamp := STAMP.search(line)):
            times.append((when({"timestamp": stamp.group(1)}), n))
        if "<task-id>" in line or "<agent-message from=" in line:
            for i in re.findall(r'(?:<task-id>|<agent-message from=\\")(\w+)', line):
                DELIVERED.setdefault(i, n)
        if '"tool_result"' in line and "agent launched" not in line:
            for i in re.findall(r'"tool_use_id":"([\w-]+)"', line):
                DELIVERED.setdefault(i, n)
        if '"queued_command"' in line:
            a = parse(line).get("attachment")
            if isinstance(a, dict) and a.get("type") == "queued_command":
                p = a.get("prompt")
                text = p if isinstance(p, str) else "\n".join(str(b.get("text", "")) for b in p or [] if isinstance(b, dict))
                if text.strip() and is_operator(text):
                    spoke = n
        elif '"type":"user"' in line and '"tool_result"' not in line:
            row = parse(line)
            if row.get("type") != "user" or row.get("isMeta") or row.get("isSidechain") or row.get("isCompactSummary") or row.get("rowSource") == "harness":
                continue
            text = "\n".join(str(b.get("text", "")) for b in blocks(row) if b.get("type") == "text")
            if text.strip() and is_operator(text):
                spoke = n
        elif '"tool_use"' in line and ('"Agent"' in line or '"Task"' in line or "arch.ps1" in line):
            row = parse(line)
            if row.get("type") == "api-request-blob" and (row.get("message") or {}).get("role") == "assistant":
                for b in blocks(row):
                    if b.get("type") == "tool_use":
                        copies.setdefault(b.get("id"), (n, b, times[-1][0] if times else 0))
            if row.get("type") != "assistant":
                continue
            for b in blocks(row):
                if b.get("type") != "tool_use" or b.get("id") in seen:
                    continue
                seen.add(b.get("id"))
                i = b.get("input") or {}
                if b.get("name") in ("Agent", "Task"):
                    agents.append((n, b.get("id"), str(i.get("prompt", "")).strip(), when(row)))
                elif "arch.ps1" in str(i.get("command", "")):
                    moves.append((n, str(i["command"]), when(row)))
    copies = {k: v for k, v in copies.items() if k not in seen}
    started = started_at(path) if any(b.get("name") in ("Agent", "Task") for _, b, _ in copies.values()) else {}
    for i, (n, b, at) in copies.items():
        given = b.get("input") or {}
        if b.get("name") in ("Agent", "Task"):
            # A copy may be written late, so its place is just after the last row from before the agent itself started.
            if started.get(i):
                agents.append((max([k for t, k in times if t <= started[i]], default=-1) + 0.5, i, str(given.get("prompt", "")).strip(), started[i]))
        elif "arch.ps1" in str(given.get("command", "")):
            moves.append((n, str(given["command"]), at))
    return sorted(agents, key=lambda a: a[0]), sorted(moves, key=lambda m: m[0]), spoke


def started_at(transcript):
    """When each agent of the chat started, from its own transcript, by the call that started it."""
    out = {}
    for meta in (Path(re.sub(r"\.jsonl$", "", str(transcript))) / "subagents").glob("*.meta.json"):
        log = Path(str(meta).replace(".meta.json", ".jsonl"))
        call = parse(meta.read_text(encoding="utf-8", errors="replace")).get("toolUseId")
        if call and log.exists():
            out[call] = next((t for t in (when(parse(x)) for x in lines_of(log)) if t), 0)
    return out


def same(a, b):
    return a.replace("\r\n", "\n").strip() == b.replace("\r\n", "\n").strip()


# What a checker ends each broken line with, for the gate to sort them by. A line without its mark holds the work.
SEVERE = 'end its line with "severe: yes" if it is lost data or a security or privacy hole, or "severe: no" if it is not. The gate sorts them.'
PLACE = 'Before that, write "fault: docs" if it is in the docs, or "fault: code" if it is only in the code.'
LISTED = 'After it, write "listed: yes" if the approved proposal lists it for this item to fix, or "listed: no" if it does not.'
MARKS = {"checked": "", "integrated": ", fault: <docs or code>, severe: <yes or no>, listed: <yes or no>", "reviewed": ", severe: <yes or no>"}
TAIL = r"\W*(?:\(unverified: .*\))?\s*$"
ENDING = r"((?:\b(?:severe|fault|listed)\s*:\s*\w+\W{0,3})+)"


def is_marked(row, mark, value):
    """Whether the line ends with this mark and this value. Only the marks count, never the words of the finding."""
    m = re.search(ENDING + TAIL, row, re.I)
    return bool(m and [v.lower() for v in re.findall(rf"(?i)\b{mark}\s*:\s*(\w+)", m.group(1))] == [value])


def with_marks(text):
    """The report with the marks of a line that runs over several put on its first one, which is the one read."""
    out, at = [], None
    for line in text.split("\n"):
        if re.match(r"\s*[-+]\s+\S", line):
            at = len(out)
        elif at is not None and (m := re.search(ENDING + r"\W*$", line, re.I)):
            out[at] += ", " + m.group(1)
        out.append(line)
    return "\n".join(out)


def brief(step, body, move="checked"):
    name, rule, evidence = STEPS[step]
    others = "; ".join(f"{s[0]}: {s[1]}" for i, s in enumerate(STEPS) if i != step)
    return f"""# Architecture step {step + 1} of {len(STEPS)}: {name}

You check one architecture rule. Judge from the code and the architecture docs, not from what anyone says about them.

**The rule.** {rule}

**The evidence.** Show {evidence}.

**Judge only this rule.** Another agent checks each of the others. Something that breaks one of them and not this one is a note here, never a broken line. If this rule has nothing to judge in the parts touched, it is not affected. The others: {others}

Check the whole product, filtered to the parts this item touches. They are listed below. Search the rest of the product for the same rule, name or data written anywhere else, and for everything that uses what the item changed. A fault this item caused or added to is a finding, even when it is already on main. A fault it had no part in is a note.

{body}

1. Read what the architecture docs under `{docs_root()}` say about the parts touched, and this repo's own rules for this one in `.specify/memory/constitution.md` where it has them.
2. Find every part touched. Open its code with the Read tool. Search results are not evidence.
3. Write one line of evidence for each part. If something is wrong or slow, find the cause in the code. A proposal made to fix a fault breaks the rule when it only reduces the effect and leaves the cause.

Change no file.

Report in exactly this form. Every holds and broken line cites at least one file and line that you opened with the Read tool, and between them they cite the code and the architecture docs. When the result is not affected, at least one note does, showing what you looked at:

Result: <holds, broken or not affected>
Reason: <one sentence>
Evidence:
- holds: <path>:<line> <what it shows>
- broken: <path>:<line> <what is wrong, and its cause>{MARKS[move]}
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
    """The check's own transcript: None while it runs, else its first report, the files it opened before it, and its agent."""
    folder = Path(re.sub(r"\.jsonl$", "", str(transcript))) / "subagents"
    for meta in folder.glob("*.meta.json"):
        info = parse(meta.read_text(encoding="utf-8", errors="replace"))
        if info.get("toolUseId") != tool_id:
            continue
        log = Path(str(meta).replace(".meta.json", ".jsonl"))
        if not log.exists() or not DELIVERED.keys() & {tool_id, log.stem.removeprefix("agent-")}:
            return None
        asked, opened, last = {}, [], ""
        for line in lines_of(log):
            for b in blocks(parse(line)) if '"tool_use' in line or '"assistant"' in line else []:
                if b.get("type") == "tool_use" and b.get("name") == "Read":
                    asked[b.get("id")] = str((b.get("input") or {}).get("file_path", "")).replace("\\", "/")
                elif b.get("type") == "tool_use" and b.get("name") == "SubagentHandback":
                    return str((b.get("input") or {}).get("message", "")), opened, log.stem.removeprefix("agent-")
                elif b.get("type") == "tool_result" and b.get("tool_use_id") in asked and not b.get("is_error"):
                    opened.append(asked[b["tool_use_id"]])
                elif b.get("type") == "text" and '"type":"assistant"' in line:
                    last = b.get("text", "")
        return (last, opened, log.stem.removeprefix("agent-")) if info.get("finished") and last else None
    return None


# A step is run at most this many times, until the operator next replies: they are told why it cannot be completed.
TRIES = 3
CITED = re.compile(r"((?:(?<!\w)[A-Za-z]:(?=[\\/])|(?<![\w./\\-])[\w-]+:(?=\w))?[\w./\\@+-]*\w\.\w+):(\d+)")
# A folder the report names in full, for which it may then write a short name before each path.
FOLDER = re.compile(r"(?<!\w)[A-Za-z]:[\\/][^\s`'\"<>|*?,;()]+|(?<![\w./\\])/[^\s`'\"<>|*?,;()]+")


def evidence_of(report):
    text = re.sub(r"[*`#]", "", report)
    result = re.search(r"(?im)^\s*Result\s*:\s*(holds|broken|not affected)\b", text)
    reason = re.search(r"(?im)^\s*Reason\s*:\s*(\S.*)$", text)
    text = with_marks(text)
    part = re.search(r"(?ims)^\s*Evidence\b[^\n]*?(?::|$)(.*)\Z", text)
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


class Report:
    """A step's report, with each line of its evidence verified against the files its checker opened.

    A line that cannot be verified is set aside and marked, and the rest still counts. A rule reported broken stays broken."""

    def __init__(self, text, opened):
        self.result, self.reason, rows = evidence_of(text)
        self.opened = {o.lower(): o for o in opened}
        self.folders = {f.replace("\\", "/").rstrip("/.").lower() for f in FOLDER.findall(text)}
        self.files, self.rows, whys = [], [], []
        for r in rows:
            why = self.unverified(r)
            whys += [why] if why else []
            self.rows.append(f"{r} (unverified: {why})" if why else r)
        self.broken = [re.sub(r"(?i)^broken\s*:\s*", "", r) for r in self.rows if re.match(r"(?i)broken\b", r)]
        self.problem = self.why_not(rows, whys)

    def unverified(self, row):
        cited, hits = CITED.findall(row), []
        if not cited:
            return "names no file and line"
        for name, line in cited:
            want = name.replace("\\", "/").lower().removeprefix("./")
            hit = next((o for o in self.opened if o == want or o.endswith("/" + want)), None) or self.short(want)
            if not hit:
                return f"cites a file it never opened: {name}"
            real = Path(self.opened[hit])
            if int(line) < 1 or real.exists() and int(line) > sum(1 for _ in lines_of(real)):
                return f"cites a line that is not there: {name}:{line}"
            hits.append(hit)
        self.files += hits
        return None

    def short(self, want):
        """The opened file cited with a short name for its folder ("W/src/a.cs", "branch:src/a.cs"): only where the report
        names that folder in full, so a file opened in one checkout never stands for the same file in another."""
        m = re.match(r"[\w-]+(?::/?|/)(.+)$", want)
        return next((f"{f}/{m.group(1)}" for f in self.folders if f"{f}/{m.group(1)}" in self.opened), None) if m else None

    def why_not(self, rows, whys):
        """Why this report does not complete its step, or None."""
        if not self.result:
            return "its report has no 'Result: holds, broken or not affected'"
        if not self.reason:
            return "its report gives no 'Reason:'"
        if not rows:
            return "its report has no evidence"
        if self.result == "broken" and not self.broken:
            return "it says broken, but no line of its evidence shows it"
        also = f"; a line {whys[0]}" if whys else ""
        if not self.files:
            return "no line of its evidence is verified" + also
        if self.result == "not affected":
            return None
        docs = f"/{docs_root().lower()}/"
        if not any(docs in f for f in self.files):
            return f"no verified line cites an architecture doc under {docs_root()}" + also
        product = [str(p).strip("/").replace("\\", "/").lower() for p in (config() or {}).get("productPaths") or []]
        if product:
            code = any(f"/{p}/" in f for p in product for f in self.files)
        else:
            code = any(docs not in f and "/.specify/" not in f and not f.endswith(".md") for f in self.files)
        return None if code else "no verified line cites code" + also


def judge(transcript, agents, since, spoke, rel, text):
    """The step as started with the fixed prompt since then: ('pass', Report), ('running', ''), ('none', why) or ('stuck', why)."""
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
        if got is None:
            continue
        report = Report(*got[:2])
        why = report.problem
        if not why:
            # Where the architect could first read it.
            report.at = max(DELIVERED.get(i, -1) for i in (a[1], got[2]))
            return "pass", report
    if report_of(transcript, started[-1][1]) is None:
        return "running", ""
    # The operator's next reply allows three more runs.
    return ("stuck" if sum(1 for a in started if a[0] > spoke) >= TRIES else "none"), why


def version(move):
    """Changes with the fixed text of the briefs, so a report made on an earlier text never answers a later one."""
    return hashlib.sha256("".join(brief(i, "", move) for i in range(len(STEPS))).encode()).hexdigest()[:6]


def rel_of(key, step, move="checked"):
    return f"{GATE}/{key}-{version(move)}-{step + 1}.md"


class Steps:
    """The eight steps for one proposal or work item: which are complete, running or missing."""

    def __init__(self, transcript, chat, since, key, body, move="checked"):
        agents, _, spoke = chat
        self.key, self.body, self.move, self.reports, self.running, self.missing, self.stuck = key, body, move, {}, [], {}, {}
        for i in range(len(STEPS)):
            verdict, detail = judge(transcript, agents, since, spoke, rel_of(key, i, move), brief(i, body, move))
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
            put(rel_of(self.key, i, self.move), brief(i, self.body, self.move))

    @property
    def complete(self):
        return len(self.reports) == len(STEPS)

    def stuck_text(self):
        return "; ".join(f"{STEPS[i][0]}: {w}" for i, w in self.stuck.items())

    def broken(self):
        return {i: r.broken for i, r in self.reports.items() if r.broken}

    def why(self):
        if self.stuck and not self.missing and not self.running:
            return "these architecture steps gave no usable evidence in " + str(TRIES) + " runs, so this cannot go ahead: " + self.stuck_text() + ". Tell the operator which steps and why. Their next reply allows three more runs."
        if not self.missing:
            return "these architecture steps are still running: " + ", ".join(STEPS[i][0] for i in self.running) + ". End your turn; you are woken when they report."
        self.write()
        todo = "\n".join(f"- {i + 1}. {STEPS[i][0]}: {why}. Prompt: {PROMPT.format(path=rel_of(self.key, i, self.move))}" for i, why in self.missing.items())
        return f"{len(self.missing)} of the {len(STEPS)} architecture steps are not complete. Start each one now with the Agent tool, all in one message, its prompt exactly as given with nothing added:\n{todo}"

    def report(self):
        """Every step's result and evidence, for the files arch.ps1 reads."""
        out = []
        for i, r in sorted(self.reports.items()):
            out += [f"## {i + 1}. {STEPS[i][0]}: {r.result}", "", r.reason, ""] + [f"- {x}" for x in r.rows if not re.match(r"(?i)broken\b", x)] + [""]
        return out


def refuse(text):
    sys.stderr.write("architecture gate: " + text + "\n")
    return 2


MOVE = re.compile(r"-(Che\w*|In\w*|Rev\w*)", re.I)  # PowerShell takes a shortened name too


def board():
    # The workflow's records are in the main checkout, whichever worktree this runs in.
    got = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True, encoding="utf-8")
    common = Path(got.stdout.strip()) if got.returncode == 0 and got.stdout.strip() else None
    path = (common.parent if common and common.name == ".git" else ROOT) / ".specify/manager/board-state.json"
    return parse(path.read_text(encoding="utf-8-sig").replace("\n", " ")) if path.exists() else {}


def proposal_body(rid):
    a = (board().get("archs") or {}).get(rid) or {}
    return (f"Check the proposal for architecture request {rid}, for item #{a.get('item', '?')}: {a.get('what', '')}\n\n"
            f"The proposal is the artifact `{a.get('artifact', '')}` on that item's issue. Read it with `gh issue artifact view`. "
            f"The parts it names: {', '.join(a.get('parts') or [])}. If its text is already in the architecture docs, check it there.")


def integrated_body(rid):
    return (f"{proposal_body(rid)}\n\nWhen the integrated docs are checked, only a fault in the docs holds the request. A fault that is only in the code goes on the leftovers list once, for the operator to decide, "
            f"unless it is lost data or a security or privacy hole. A fault in the code that the approved proposal lists for the same item to fix doesn't hold the request, even if it is lost data or a security or privacy hole. "
            f"It goes on the leftovers list, and still blocks that item's finished-code check. Report each one as broken, and {SEVERE} {PLACE} {LISTED}")


def is_leftover(row):
    """A fault only in the code, found once the docs are integrated, that is not severe or that the approved proposal lists for
    this item to fix. The item's own finished-code check still holds on it. A line without its marks holds the request."""
    return is_marked(row, "fault", "code") and (is_marked(row, "severe", "no") or is_marked(row, "severe", "yes") and is_marked(row, "listed", "yes"))


def worktree_of(item):
    """The worktree where a work item is built, and its commit."""
    out = subprocess.run(["git", "-C", str(ROOT), "worktree", "list", "--porcelain"], capture_output=True, text=True, encoding="utf-8").stdout
    for m in re.finditer(r"(?m)^worktree (.+)\r?\nHEAD (\w+)", out):
        current = Path(m.group(1).strip()) / ".specify/items/current.json"
        if current.exists() and str(json.loads(current.read_text(encoding="utf-8-sig")).get("number")) == item:
            return Path(m.group(1).strip()), m.group(2)
    return None, None


def deviations_of(item):
    """The deviations from the docs recorded with deviation.ps1 for this item's work (on its parent, when it has one)."""
    kept = [d for r in board().values() if isinstance(r, dict) and isinstance(r.get("deviations"), list) for d in r["deviations"]
            if str(d.get("item")) == item and d.get("owner") == "architect" and d.get("decided") != "rejected"]
    if not kept:
        return ""
    rows = "\n".join(f"- Approved: {d.get('was')} Built: {d.get('now')} Technical reason: {d.get('reason')}" for d in kept)
    return (f"\n\nThe recorded deviations from the docs, which the architect answers when all of the work is finished:\n\n{rows}\n\n"
            "One of these is not a fault, unless its reason is not technical or it is lost data or a security or privacy hole.")


def done_body(item, tree, head):
    listed = "\n".join(item_parts.listed(item_parts.parts(tree, item, head))) or "- none found: use the change"
    body = (f"Check the finished code of work item #{item}, at commit {head} in the worktree `{tree.as_posix()}`.\n\n"
            f"The change is `git -C \"{tree.as_posix()}\" diff origin/main...{head}`. Its brief is issue #{item}. Open the files in that worktree.\n\n"
            f"The parts this item touches, from every pull request of it, merged or not:\n\n{listed}")
    body += deviations_of(item)
    last = last_round(item, tree, head)
    if last:
        body += (f"\n\nThe last round was on commit {last['head']}. From the second round on, a new finding in code that has not changed since the last round is a blocker only if it is lost data or a security or privacy hole. "
                 "Any other goes on the leftovers list once, for the operator to decide.")
    return f"{body}\n\nReport each one as broken, and {SEVERE}" if last else f"{body}\n\nReport each fault as broken, and {SEVERE}"


def rounds_before(item, tree, head):
    """The rounds before this commit's, oldest first: the commit and the blockers of each. None for the first round. A
    review recorded before rounds kept their blockers did not cover the whole product, so it is not a round."""
    r = (board().get(item) or {}).get("archReview") or {}
    rounds = r.get("earlier") or [x for x in [r.get("previous")] if x]
    if r and r.get("head") != head:
        if not isinstance(r.get("blocked"), list):
            return []
        rounds = [*rounds, r]
    if not rounds:
        return []
    there = subprocess.run(["git", "-C", str(tree), "merge-base", "--is-ancestor", str(rounds[-1]["head"]), head], capture_output=True)
    return rounds if there.returncode == 0 else []


def last_round(item, tree, head):
    return next(reversed(rounds_before(item, tree, head)), None)


PLACES = re.compile(CITED.pattern + r"((?:\s*(?:-|(?:,|and|,\s*and)\s*:)\d+)*)")
NEAR = 3  # a finding this many lines or fewer from a blocker's is about the same place


def places_of(row):
    """Every file and lines a finding cites, with ranges ("a.md:3-5") and further lines ("a.cs:3, :9 and :12")."""
    out = []
    for name, line, more in PLACES.findall(row):
        spans = [[int(line), int(line)]]
        for mark, n in re.findall(r"([-:])(\d+)", more):
            if mark == "-":
                spans[-1][1] = max(int(n), spans[-1][0])
            else:
                spans.append([int(n), int(n)])
        out += [(name.replace("\\", "/"), lo, hi) for lo, hi in spans]
    return out


def is_same_file(a, b):
    return a == b or a.endswith("/" + b) or b.endswith("/" + a)


def moved(place, hunks):
    """Where the lines of a place are after these changes to its file."""
    name, first, last = place
    lo, hi = first, last
    for a, b, c, d in hunks:
        start = a if b else a + 1
        if start + b <= first:
            lo, hi = lo + d - b, hi + d - b
        elif start <= last:
            lo, hi = min(lo, c), max(hi + d - b, c + d - 1)
    return name, lo, hi


def hunks_of(tree, a, b):
    """The changed lines of each file between two commits, as (from, count, to, count). None when git cannot say."""
    got = subprocess.run(["git", "-C", str(tree), "-c", "core.quotepath=off", "diff", "-U0", "--no-color", "--no-ext-diff", "--no-renames", str(a), str(b)], capture_output=True, text=True, encoding="utf-8", errors="replace")
    if got.returncode:
        return None
    out = {}
    for part in re.split(r"(?m)^diff --git ", got.stdout)[1:]:
        name = re.match(r"a/(.+) b/\1\n", part)
        if name:
            out[name.group(1)] = [(int(w), int(x or 1), int(y), int(z or 1)) for w, x, y, z in re.findall(r"(?m)^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", part)]
    return out


def merged_changes(item, tree, head):
    """For an item that has merged, the lines this pull request changes on top of main. None for any other item, or when
    git cannot say: every finding is then judged as before."""
    moves = (board().get(item) or {}).get("moves") or []
    if not any(m.get("shift") == "Merged" for m in moves if isinstance(m, dict)):
        return None
    base = subprocess.run(["git", "-C", str(tree), "merge-base", "origin/main", head], capture_output=True, text=True).stdout.strip()
    hunks = hunks_of(tree, base, head) if base else None
    return None if hunks is None else [(f, c, c + max(d, 1) - 1) for f, hs in hunks.items() for _, _, c, d in hs]


def is_near(row, places):
    """Whether a finding cites a line at, or within NEAR lines of, one of these places."""
    return any(is_same_file(c[0], k[0]) and c[1] <= k[2] + NEAR and k[1] <= c[2] + NEAR for c in places_of(row) for k in places)


def known_places(tree, rounds, head):
    """Where the blockers of every earlier round are now. A place that cannot be followed is its whole file."""
    out = []
    for r in rounds:
        hunks = hunks_of(tree, r["head"], head)
        for p in [p for row in r.get("blocked") or [] for p in places_of(row)]:
            if hunks is None:
                out.append((p[0], 0, float("inf")))
            else:
                out += [moved(p, h) for f, h in hunks.items() if is_same_file(f, p[0])] or [p]
    return out


def is_late(row, known, changed):
    """A new finding, after the first round, in files that have not changed since the last one and not at the place of
    any earlier round's blocker. One not marked "severe: no" is never late."""
    cited = places_of(row)
    if not cited or not is_marked(row, "severe", "no") or any(is_same_file(c[0], f) for c in cited for f in changed):
        return False
    return not is_near(row, known)


def is_old(row, merged):
    """A finding away from every line this pull request changes, in an item that has already merged: a leftover."""
    return bool(places_of(row)) and is_marked(row, "severe", "no") and not is_near(row, merged)


def since_of(moves, rid, after):
    """Where the proposal was last drafted or approved: steps from before that were run on something else."""
    return max([m[0] for m in moves if re.search(rf"-({after})\b", m[1], re.I) and re.search(rf"-Id[\s:='\"]+{rid}\b", m[1], re.I)], default=-1)


def docs_commits():
    """The times of the commits here that changed the architecture docs, oldest first."""
    out = subprocess.run(["git", "-C", str(ROOT), "log", "--format=%ct", "--", docs_root()], capture_output=True, text=True, encoding="utf-8").stdout
    return sorted(int(x) for x in out.split())


def round_of(transcript, chat, rid):
    """Where the current round of steps on the integrated docs starts. It is the approval, until a round is complete with
    findings, -Integrated has been run on them, and a later commit changes the architecture docs: that commit starts the
    next round. With no such commit the first results stand."""
    agents, moves, _ = chat
    since, commits = since_of(moves, rid, "Approved"), docs_commits()
    while True:
        steps = Steps(transcript, chat, since, f"request-{rid}", integrated_body(rid), "integrated")
        if not steps.complete or all(is_leftover(x) for rows in steps.broken().values() for x in rows):
            return since
        read = max(r.at for r in steps.reports.values())
        refused = [m[2] for m in moves if m[0] > read and m[2] and re.search(r"-In\w*", m[1], re.I) and re.search(rf"-Id[\s:='\"]+{rid}\b", m[1], re.I)]
        fixed = next((c for c in commits if refused and c > refused[0]), None)
        if fixed is None:
            return since
        # Only a step started after that commit is of the new round.
        since = max([since, read] + [a[0] for a in agents if a[3] <= fixed])


def arch_move(call, command):
    """arch.ps1 -Checked, -Integrated and -Reviewed each need all eight steps, for that proposal or that commit."""
    kind = MOVE.search(command).group(1).lower()
    transcript = call["transcript_path"]
    chat = read_chat(transcript)
    if kind.startswith("rev"):
        ident = re.search(r"-Item[\s:='\"#]+(\d+)", command, re.I)
        if not ident:
            return "name the work item: -Reviewed -Item <number>"
        item = ident.group(1)
        tree, head = worktree_of(item)
        if not tree:
            return f"no worktree here is building #{item}"
        if not os.path.samefile(tree, ROOT):
            return f"#{item} is checked by its own worker, in {tree.as_posix()}"
        steps = Steps(transcript, chat, -1, f"done-{item}-{head[:10]}", done_body(item, tree, head), "reviewed")
        if not steps.complete:
            return round_hold(item, tree) or f"#{item} at {head[:7]}: {steps.why()}"
        rounds = rounds_before(item, tree, head)
        changed = item_parts.changed(tree, rounds[-1]["head"], head) if rounds else set()
        known = known_places(tree, rounds, head)
        merged = merged_changes(item, tree, head)
        rows = [(is_old(x, merged) if merged is not None else bool(rounds) and is_late(x, known, changed), f"{STEPS[i][0]}: {x}") for i, broken in steps.broken().items() for x in broken]
        found, late = [f"- **blocker** {x}" for no, x in rows if not no], [f"- **minor** {x}" for no, x in rows if no]
        tail = (["", "## Leftovers", "", *late] if late else []) + ["", f"Open blockers: {len(found)}", f"Minor findings: {len(late)}"]
        target = tree / f".specify/reviews/arch-review-{item}.md"
    else:
        ident = re.search(r"-Id[\s:='\"]+(\d+)", command, re.I)
        if not ident:
            return "name the request as a plain number: -Id <number>"
        rid = ident.group(1)
        after = "Drafted" if kind.startswith("che") else "Approved"
        since = since_of(chat[1], rid, after) if after == "Drafted" else round_of(transcript, chat, rid)
        is_in_docs = after == "Approved"
        steps = Steps(transcript, chat, since, f"request-{rid}", integrated_body(rid) if is_in_docs else proposal_body(rid), "integrated" if is_in_docs else "checked")
        if not steps.complete:
            return f"request {rid}, since it was {after.lower()}: {steps.why()}"
        rows = [(is_in_docs and is_leftover(x), f"- {STEPS[i][0]}: {x}") for i, broken in steps.broken().items() for x in broken]
        found, late = [x for no, x in rows if not no], [x for no, x in rows if no]
        target, tail = ROOT / f".specify/reviews/arch-check-{rid}.md", (["", "## Leftovers", "", *late] if late else []) + ["", f"Open findings: {len(found)}"]
    # The file arch.ps1 reads is made from the steps' own reports, never one the architect wrote.
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("\n".join(steps.report() + ["## Broken", ""] + (found or ["None."]) + tail) + "\n", encoding="utf-8")
    # A record that this gate wrote that report, for this move, now. arch.ps1 takes no report without one, and uses it once,
    # so a move this gate did not see is refused however arch.ps1 was started.
    proof = target.parent.parent / "manager/arch-gate" / f"{target.stem}.pass"
    proof.parent.mkdir(parents=True, exist_ok=True)
    ignore = proof.parent / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")
    name = "reviewed" if kind.startswith("rev") else "checked" if kind.startswith("che") else "integrated"
    proof.write_text(json.dumps({"move": name, "hash": hashlib.sha256(target.read_bytes()).hexdigest().upper(),
                                 "head": head if name == "reviewed" else "", "at": datetime.now(timezone.utc).isoformat()}), encoding="utf-8")
    return None


def round_hold(item, tree):
    """Why a new round may not start on this item yet: the blind review has not reported on the last one."""
    got = subprocess.run(["pwsh", "-NoProfile", "-File", str(Path(__file__).with_name("round-hold.ps1")), "-Id", item, "-Root", str(tree)], capture_output=True, text=True, encoding="utf-8", errors="replace")
    return (got.stdout.strip() or got.stderr.strip()[-400:] or "the last round could not be checked") if got.returncode else None


def step_start(call, prompt):
    """Starting a step: writes its brief, and refuses one that has had its runs."""
    m = re.fullmatch(re.escape(PROMPT.format(path=f"{GATE}/@.md")).replace("@", r"(request|done)-(\d+)(?:-(\w{10}))?(?:-(\w{6}))?-([1-8])"), prompt)
    if not m:
        return None
    kind, num, commit, step = m.group(1), m.group(2), m.group(3), int(m.group(5)) - 1
    chat = read_chat(call["transcript_path"])
    if kind == "request":
        key, body, since, move = f"request-{num}", proposal_body(num), since_of(chat[1], num, "Drafted|Approved"), "checked"
        if since >= 0 and since == since_of(chat[1], num, "Approved"):
            body, move = integrated_body(num), "integrated"
            since = round_of(call["transcript_path"], chat, num)
    else:
        tree, head = worktree_of(num)
        if not tree or head[:10] != commit:
            return f"#{num} is no longer at commit {commit}. Run arch.ps1 -Reviewed -Item {num} for the prompts of the commit it is at."
        key, body, since, move = f"done-{num}-{commit}", done_body(num, tree, head), -1, "reviewed"
    if m.group(4) != version(move):
        return "that prompt is for an earlier text of the step. Run the arch.ps1 move again, by its full path, for the current prompts."
    verdict, why = judge(call["transcript_path"], chat[0], since, chat[2], rel_of(key, step, move), brief(step, body, move))
    if verdict == "stuck":
        return f"{STEPS[step][0]} gave no usable evidence in {TRIES} runs: {why}. Tell the operator. Their next reply allows three more runs."
    why = round_hold(num, tree) if kind == "done" else None
    if why:
        return why
    put(rel_of(key, step, move), brief(step, body, move))
    return None


def main():
    global ROOT
    call = parse(sys.stdin.buffer.read().decode("utf-8", "replace"))
    event = call.get("hook_event_name") or (sys.argv[1] if len(sys.argv) > 1 else "")
    given = call.get("tool_input") or {}
    command = str(given.get("command", "")) if call.get("tool_name") in ("PowerShell", "Bash") else ""
    prompt = str(given.get("prompt", "")).strip() if call.get("tool_name") in ("Agent", "Task") else ""
    # A quoted text that only names a move is not one. A move run from inside quotes is refused by arch.ps1 itself.
    bare = re.sub(r"""(["'])((?:(?!\1)[^\r\n])*)\1""", lambda m: "''" if re.search(r"arch\.ps1[ \t]", m.group(2), re.I) else m.group(0), command)
    moving = re.search(r"(?<!\w)arch\.ps1\b[^|;&\r\n]*\s" + MOVE.pattern, bare, re.I)
    # Everything else is conversation or other work, and is never held.
    if event != "PreToolUse" or not (moving or f"{GATE}/" in prompt):
        return 0
    ROOT = checkout_of(call)
    c = config()
    if c is None or c.get("architect") is False:
        return 0
    # A proposal's steps are the architect's to run. Finished code's are its own worker's, and never the architect's.
    of_code = moving.group(1).lower().startswith("rev") if moving else f"{GATE}/done-" in prompt
    if of_code and is_architect(call):
        return refuse("a worker runs the eight checks on its own finished code. The architect does not run them.")
    if not of_code and not is_architect(call):
        return refuse("arch.ps1 -Checked and -Integrated are run only in the architect's chat, after its eight steps.") if moving else 0
    try:
        why = arch_move(call, command) if moving else step_start(call, prompt)
        return refuse(why) if why else 0
    except Exception as e:  # nothing passes when the gate itself fails
        return refuse(f"it could not be checked ({type(e).__name__}: {e}), so this is held.")


if __name__ == "__main__":
    sys.exit(main())
