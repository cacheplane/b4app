#!/usr/bin/env python3
"""A stand-in for the `claude` CLI's stream-json mode used by fixture tests. Shapes follow the frames
recorded from Claude Code 2.1.282 (docs/research/2026-10-30-claude-cli-stream-protocol.md and the
2026-10-31 probe). Behavior is scripted by the user text: "tool" asks for a Bash permission,
"question" asks an AskUserQuestion, "elicitation" sends an MCP elicitation, "hang" waits for an
interrupt, "exitplan [<mode>]" makes an approved ExitPlanMode call that leaves plan mode (for <mode>, else default) with only a status frame, "crash" exits mid-turn, "fail" returns an error result, "brokenstep" runs a Bash step that fails and then fails the turn, "subagent" replays subagent-run.jsonl (a turn in which one Agent call runs
two tools, recorded on 2.1.282) frame by frame, and writes only the parent's lines to the transcript, as the
real CLI does. Resuming session "missing" fails as
the real CLI does; "missing-late" fails the same way, but its stderr line is written by a grandchild
300 ms after the fake has exited (stderr ends only then). Never a substitute for the real CLI in
anything the docs call live-tested. "replay <fixture> [pause <n>[,<n>...]]" replays a recording: <fixture>
is a name in this folder (".jsonl" optional) or an absolute path. Its lines go out from 0 up to the first
pause (all of them with no pause); each later user message or control request (answered as below) sends
the lines up to the next pause, then the rest. A pause written <n>@<seconds> waits that long instead
and reads nothing. "steer <n>" is the same as "pause <n>": the test writes the steered message when
the fake has reached line n, and the fake sends nothing new for it. The k-th user message from the replay's own on replaces,
in every line sent, the uuid of the recording's k-th replayed owner message (a replayed user frame with
no origin). Nothing else is sent for those messages and no transcript is written; afterwards the fake
answers stdin as usual. FAKE_CLAUDE_LOG=<file> appends one JSON line for the argv at
start, one per control request and one per user message (its text, uuid and the permission mode it found), in order; FAKE_CLAUDE_REJECT_CONTROL=<subtype>
answers that control request with "Unsupported control request subtype: <subtype>" and no error code;
FAKE_CLAUDE_REFUSE_CODE=<subtype>:<code> refuses that control request with the error_code <code> and a text naming a path.
State is per process, as in Claude Code. set_model sets the applied model (null, absent and "default" give
claude-fake-default; "not-a-model" is refused, catalog_unknown; a non-string, invalid_request).
set_permission_mode answers {"mode"} and a status frame for acceptEdits, auto, bypassPermissions, default,
dontAsk and plan ("manual" is default); bypassPermissions needs --allow-dangerously-skip-permissions,
--dangerously-skip-permissions or --permission-mode bypassPermissions (else bypass_not_launched), and is
refused as bypass_disabled when <cwd>/.claude/settings.json or $CLAUDE_CONFIG_DIR/settings.json has
permissions.disableBypassPermissionsMode "disable". apply_flag_settings shallow-merges into a flag layer (a
top-level null clears the key); list_permission_rules lists each --add-dir (source cliArg) and the flag layer's
permissions.additionalDirectories (source localSettings); get_settings answers the flag layer and the applied
model. FAKE_CLAUDE_BYPASS=disabled|restricted refuses bypassPermissions whatever the argv;
FAKE_CLAUDE_IGNORE_ALLOW_FLAG=1 behaves as a process launched before --allow-dangerously-skip-permissions
was passed (the flag does not make bypass available); FAKE_CLAUDE_DEFAULT_MODE is the launch mode when
--permission-mode is absent and effective.permissions.defaultMode in get_settings; FAKE_CLAUDE_DROP_DIRECTORY=<path>
leaves that path out of list_permission_rules and FAKE_CLAUDE_RESOLVE_DIRECTORIES=1 lists the real paths;
FAKE_CLAUDE_EXIT_ON_CONTROL=<subtype> exits with status 1 on that request, answering nothing.
FAKE_CLAUDE_IGNORE_EOF=1 keeps the process alive after stdin closes, to check shutdown's deadline.
FAKE_CLAUDE_LOGIN_NO_URL_PID_FILE=<path> closes login stdout without a URL, writes its PID, and stays alive.
A paused replay answers the five settings requests and stays paused. A stop_task control for a task a replayed recording
started (task_started) and has not ended (task_notification) answers success and then sends that task's
task_notification "stopped"; with FAKE_CLAUDE_STOP_TASK_SILENT=1 it answers success and sends nothing, and an
unknown task id answers success and sends nothing."""
import json
import os
import sys
import time

args = sys.argv[1:]
if args[:1] == ["--version"]:
    print("2.1.282 (Claude Code)")
    sys.exit(0)
if args[:3] == ["auth", "status", "--json"]:
    delay = os.environ.get("FAKE_CLAUDE_SLOW_AUTH_FILE")
    if delay and os.path.exists(delay):
        time.sleep(2.2)
    email = "owner@example.com"
    if os.environ.get("FAKE_CLAUDE_EMAIL_FILE"):
        with open(os.environ["FAKE_CLAUDE_EMAIL_FILE"]) as f:
            email = f.read().strip()
        if os.environ.get("FAKE_CLAUDE_NEXT_EMAIL"):
            with open(os.environ["FAKE_CLAUDE_EMAIL_FILE"], "w") as f:
                f.write(os.environ["FAKE_CLAUDE_NEXT_EMAIL"])
    print(json.dumps({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty",
                      "email": email, "orgName": "Owner", "subscriptionType": "max",
                      "projectsDirectory": os.environ.get("FAKE_CLAUDE_PROJECTS", "/tmp/fake-claude-projects"),
                      "configDirectory": "/tmp/fake-claude"}))
    sys.exit(0)
if args[:2] == ["auth", "login"]:
    pid_file = os.environ.get("FAKE_CLAUDE_LOGIN_NO_URL_PID_FILE")
    if pid_file:
        with open(pid_file, "w") as file:
            file.write(str(os.getpid()))
        sys.stdout.close()
        time.sleep(20)
        sys.exit(0)
    print("Browser didn't open? Use the url below to sign in:")
    print("https://claude.ai/oauth/authorize?fake=1&state=abc")
    sys.stdout.flush()
    time.sleep(0.5)
    sys.exit(0)

if "--input-format" not in args or "stream-json" not in args:
    sys.stderr.write("fake-claude: unsupported arguments %r\n" % args)
    sys.exit(2)
if "--bare" in args:
    sys.stderr.write("fake-claude: --bare must never be passed\n")
    sys.exit(3)


# What `initialize` lists, in 2.1.282's shape: a built-in, a plugin skill with an alias and a hint,
# and one entry the app must drop (a name no composer token can spell).
COMMANDS = [
    {"name": "context", "description": "Show what is using the context window", "argumentHint": "", "builtin": True},
    {"name": "compact", "description": "Summarize the conversation so far\nand free up context.", "argumentHint": "[instructions]", "builtin": True},
    {"name": "superpowers:brainstorming", "description": "(superpowers) Work out what to build before building it", "argumentHint": "",
     "aliases": ["brainstorming"]},
    {"name": "not a command", "description": "dropped", "argumentHint": ""},
]
# A project's own commands, as Claude Code finds them: one per file in <cwd>/.claude/commands.
_project = os.path.join(os.getcwd(), ".claude", "commands")
if os.path.isdir(_project):
    COMMANDS = COMMANDS + [{"name": name[:-3], "description": "(project) " + name[:-3], "argumentHint": ""}
                           for name in sorted(os.listdir(_project)) if name.endswith(".md")]

def arg(name):
    return args[args.index(name) + 1] if name in args else None


session_id = arg("--session-id") or arg("--resume") or "11111111-1111-4111-8111-111111111111"
resumed = arg("--resume") is not None


def send(obj):
    obj.setdefault("session_id", session_id)
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def log(text):
    sys.stderr.write("fake-claude: " + text + "\n")
    sys.stderr.flush()


def record_log(obj):
    path = os.environ.get("FAKE_CLAUDE_LOG")
    if path:
        with open(path, "a") as f:
            f.write(json.dumps(obj) + "\n")


log("argv %r" % args)
# The adapter's one-time read of the commands runs in a folder of its own; it is logged apart from
# the sessions, so a test that counts launches counts conversations.
if os.path.basename(os.getcwd()).startswith("b4app-claude-commands-"):
    record_log({"commandRead": args})
else:
    record_log({"argv": args})
if resumed and session_id == "missing-late":
    import subprocess
    # Only stderr is inherited: stdout reaches EOF when this process exits, stderr 300 ms later.
    subprocess.Popen(["/bin/sh", "-c", "sleep 0.3; echo 'No conversation found with session ID: missing-late' >&2"],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    send({"type": "result", "subtype": "error_during_execution", "duration_ms": 0, "is_error": True,
          "num_turns": 0, "stop_reason": None, "total_cost_usd": 0, "errors": []})
    sys.exit(1)
if resumed and session_id == "missing":
    send({"type": "result", "subtype": "error_during_execution", "duration_ms": 0, "is_error": True,
          "num_turns": 0, "stop_reason": None, "total_cost_usd": 0, "errors": []})
    sys.stderr.write("No conversation found with session ID: missing\n")
    sys.exit(1)

projects = os.environ.get("FAKE_CLAUDE_PROJECTS")
transcript = None
if projects:
    # Match Foundation's canonical spelling for the Mac's /var and /tmp aliases.
    cwd = os.getcwd()
    if cwd.startswith(("/private/var/", "/private/tmp/")):
        cwd = cwd[len("/private"):]
    folder = os.path.join(projects, "-" + cwd.strip("/").replace("/", "-"))
    os.makedirs(folder, exist_ok=True)
    transcript = open(os.path.join(folder, session_id + ".jsonl"), "a")


def record(obj):
    if transcript:
        transcript.write(json.dumps(dict(obj, cwd=os.getcwd(), sessionId=session_id)) + "\n")
        transcript.flush()


def read():
    while True:
        line = sys.stdin.readline()
        if line:
            break
        if os.environ.get("FAKE_CLAUDE_IGNORE_EOF") != "1":
            log("stdin closed; exiting")
            sys.exit(0)
        time.sleep(0.1)
    msg = json.loads(line)
    log("<- " + line.strip()[:300])
    if msg.get("type") == "control_request":
        record_log({"control": msg["request"].get("subtype"), "request": msg["request"]})
    elif msg.get("type") == "user":
        record_log({"user": msg["message"]["content"][0]["text"], "uuid": msg.get("uuid"), "mode": current_mode})
    return msg


def wait_control_response(request_id):
    while True:
        msg = read()
        if msg.get("type") == "control_response" and msg.get("response", {}).get("request_id") == request_id:
            return msg["response"]
        if msg.get("type") == "control_request" and msg["request"].get("subtype") == "interrupt":
            send({"type": "control_response", "response": {"subtype": "success", "request_id": msg["request_id"],
                                                           "response": {"still_queued": 0, "cancelled": True}}})
            return {"subtype": "interrupted"}
        log("ignoring %s while waiting for %s" % (msg.get("type"), request_id))


counter = 0

DEFAULT_MODEL = "claude-fake-default"
VALID_MODES = ["acceptEdits", "auto", "bypassPermissions", "default", "dontAsk", "plan"]
SETTINGS_SUBTYPES = ("set_model", "set_permission_mode", "apply_flag_settings", "list_permission_rules", "get_settings")
current_mode = arg("--permission-mode") or os.environ.get("FAKE_CLAUDE_DEFAULT_MODE") or "default"
applied_model = arg("--model") or DEFAULT_MODEL
flag_layer = {}
# The tasks a replayed recording started and has not ended: task id to its launching call.
replayed_tasks = {}


def next_id(prefix):
    global counter
    counter += 1
    return "%s_%d" % (prefix, counter)


def stream_text(user_uuid, text):
    message_id = next_id("msg")
    send({"type": "stream_event", "event": {"type": "message_start", "message": {"id": message_id, "role": "assistant", "content": []}},
          "parent_tool_use_id": None, "user_message_uuid": user_uuid})
    send({"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
          "parent_tool_use_id": None, "user_message_uuid": user_uuid})
    half = max(1, len(text) // 2)
    for piece in (text[:half], text[half:]):
        if piece:
            send({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": piece}},
                  "parent_tool_use_id": None, "user_message_uuid": user_uuid})
    send({"type": "stream_event", "event": {"type": "content_block_stop", "index": 0}, "parent_tool_use_id": None, "user_message_uuid": user_uuid})
    send({"type": "stream_event", "event": {"type": "message_stop"}, "parent_tool_use_id": None, "user_message_uuid": user_uuid})
    message = {"id": message_id, "role": "assistant", "model": "claude-fake", "content": [{"type": "text", "text": text}],
               "stop_reason": "end_turn", "usage": {"input_tokens": 1, "output_tokens": 1}}
    send({"type": "assistant", "message": message, "parent_tool_use_id": None, "uuid": next_id("uuid"), "user_message_uuid": user_uuid})
    record({"type": "assistant", "uuid": next_id("uuid"), "message": message})
    return message_id


def rate_limit():
    # The plan windows the tests pin: 91% of the 5-hour window, 48% of the week.
    now = int(time.time())
    five, week = now + 2280, now + 400000
    send({"type": "rate_limit_event", "uuid": next_id("uuid"), "session_id": "fake",
          "rate_limit_info": {"status": "allowed", "rateLimitType": "five_hour", "utilization": 0.91,
                              "resetsAt": five,
                              "unifiedWindows": {"five_hour": {"utilization": 0.91, "resetsAt": five},
                                                 "seven_day": {"utilization": 0.48, "resetsAt": week}}}})


def result(user_uuid, is_error=False, text="", terminal_reason=None, subtype="success"):
    rate_limit()
    send({"type": "result", "subtype": subtype, "is_error": is_error, "duration_ms": 10, "num_turns": 1,
          "total_cost_usd": 0.001, "result": text, "stop_reason": "end_turn", "terminal_reason": terminal_reason,
          "permission_denials": [], "user_message_uuid": user_uuid, "errors": []})


def respond(msg, payload=None):
    send({"type": "control_response", "response": {"subtype": "success", "request_id": msg["request_id"],
                                                   "response": {} if payload is None else payload}})


def refuse(msg, text, code=None):
    response = {"subtype": "error", "request_id": msg["request_id"], "error": text}
    if code:
        response["error_code"] = code
    send({"type": "control_response", "response": response})


def settings_disable_bypass():
    paths = [os.path.join(os.getcwd(), ".claude", "settings.json")]
    if os.environ.get("CLAUDE_CONFIG_DIR"):
        paths.append(os.path.join(os.environ["CLAUDE_CONFIG_DIR"], "settings.json"))
    for path in paths:
        try:
            with open(path) as f:
                if json.load(f).get("permissions", {}).get("disableBypassPermissionsMode") == "disable":
                    return True
        except (OSError, ValueError, AttributeError):
            pass
    return False


def bypass_launched():
    if "--dangerously-skip-permissions" in args or arg("--permission-mode") == "bypassPermissions":
        return True
    return "--allow-dangerously-skip-permissions" in args and not os.environ.get("FAKE_CLAUDE_IGNORE_ALLOW_FLAG")


def answer_settings(msg):
    global current_mode, applied_model
    request = msg["request"]
    subtype = request["subtype"]
    if subtype == "set_model":
        model = request.get("model")
        if model is not None and not isinstance(model, str):
            return refuse(msg, "set_model: model must be a string", "invalid_request")
        if model == "not-a-model":
            return refuse(msg, "Model 'not-a-model' not found", "catalog_unknown")
        applied_model = DEFAULT_MODEL if model in (None, "default") else model
        return respond(msg)
    if subtype == "set_permission_mode":
        mode = request.get("mode")
        if mode == "manual":
            mode = "default"
        if mode not in VALID_MODES:
            return refuse(msg, "Cannot set permission mode: must be one of " + ", ".join(VALID_MODES), "invalid_mode")
        if mode == "bypassPermissions":
            blocked = os.environ.get("FAKE_CLAUDE_BYPASS")
            if blocked == "restricted":
                return refuse(msg, "Cannot set permission mode to bypassPermissions in restricted mode", "bypass_restricted")
            if blocked == "disabled" or settings_disable_bypass():
                return refuse(msg, "Cannot set permission mode to bypassPermissions because it is disabled by settings or configuration", "bypass_disabled")
            if not bypass_launched():
                return refuse(msg, "Cannot set permission mode to bypassPermissions because the session was not launched with --dangerously-skip-permissions", "bypass_not_launched")
        current_mode = mode
        respond(msg, {"mode": mode})
        send({"type": "system", "subtype": "status", "status": None, "permissionMode": mode, "uuid": next_id("uuid")})
        return
    if subtype == "apply_flag_settings":
        for key, value in (request.get("settings") or {}).items():
            if value is None:
                flag_layer.pop(key, None)
            else:
                flag_layer[key] = value
        return respond(msg)
    if subtype == "list_permission_rules":
        directories = [(value, "cliArg") for value in values_of("--add-dir")]
        extra = (flag_layer.get("permissions") or {}).get("additionalDirectories") or []
        directories += [(value, "localSettings") for value in extra]
        drop = os.environ.get("FAKE_CLAUDE_DROP_DIRECTORY")
        listed = []
        for path, source in directories:
            if path == drop:
                continue
            if os.environ.get("FAKE_CLAUDE_RESOLVE_DIRECTORIES"):
                path = os.path.realpath(path)
            listed.append({"path": path, "source": source})
        return respond(msg, {"state": {"rules": [], "workspaceDirectories": listed, "originalCwd": os.getcwd(),
                                       "managedOnly": False}})
    permissions = {}
    if os.environ.get("FAKE_CLAUDE_DEFAULT_MODE"):
        permissions["defaultMode"] = os.environ["FAKE_CLAUDE_DEFAULT_MODE"]
    respond(msg, {"effective": {"permissions": permissions},
                  "sources": [{"source": "flagSettings", "settings": flag_layer}],
                  "applied": {"model": applied_model, "effort": "medium"}})


def values_of(name):
    return [args[i + 1] for i, value in enumerate(args) if value == name and i + 1 < len(args)]


def answer_control(msg):
    request = msg["request"]
    if request.get("subtype") == os.environ.get("FAKE_CLAUDE_EXIT_ON_CONTROL"):
        log("exiting on %s" % request.get("subtype"))
        os._exit(1)
    if request.get("subtype") == "initialize":
        send({"type": "system", "subtype": "hook_started", "hook_name": "SessionStart:startup", "uuid": next_id("uuid")})
        send({"type": "control_response", "response": {"subtype": "success", "request_id": msg["request_id"], "response": {
            "commands": COMMANDS, "agents": [], "models": [], "account": {"email": "owner@example.com", "organization": "Owner",
                                                                    "subscriptionType": "max", "apiProvider": "firstParty"},
            "current_permission_mode": current_mode, "session_state": "idle", "pid": os.getpid()}}})
    elif request.get("subtype") == os.environ.get("FAKE_CLAUDE_REFUSE_CODE", ":").split(":", 1)[0]:
        refuse(msg, "Refused with a code: /secret/path", os.environ["FAKE_CLAUDE_REFUSE_CODE"].split(":", 1)[1])
    elif request.get("subtype") == os.environ.get("FAKE_CLAUDE_REJECT_CONTROL"):
        send({"type": "control_response", "response": {"subtype": "error", "request_id": msg["request_id"],
                                                       "error": "Unsupported control request subtype: " + request["subtype"]}})
    elif request.get("subtype") == "interrupt":
        send({"type": "control_response", "response": {"subtype": "success", "request_id": msg["request_id"],
                                                       "response": {"still_queued": 0, "cancelled": False}}})
    elif request.get("subtype") == "stop_task":
        send({"type": "control_response", "response": {"subtype": "success", "request_id": msg["request_id"], "response": {}}})
        task_id = request.get("task_id")
        if task_id in replayed_tasks and os.environ.get("FAKE_CLAUDE_STOP_TASK_SILENT") != "1":
            send({"type": "system", "subtype": "task_notification", "task_id": task_id,
                  "tool_use_id": replayed_tasks.pop(task_id), "status": "stopped",
                  "output_file": "/work/tasks/tasks/%s.output" % task_id, "summary": "stopped",
                  "uuid": next_id("uuid")})
    elif request.get("subtype") in SETTINGS_SUBTYPES:
        answer_settings(msg)
    else:
        send({"type": "control_response", "response": {"subtype": "success", "request_id": msg["request_id"], "response": {}}})


def replay(msg, text):
    parts = text.split()
    name = parts[1]
    pauses = []
    if len(parts) >= 4 and parts[2] in ("pause", "steer"):
        for entry in parts[3].split(","):
            at, _, seconds = entry.partition("@")
            pauses.append((int(at), float(seconds) if seconds else None))
    if not os.path.isabs(name):
        name = os.path.join(os.path.dirname(os.path.abspath(__file__)), name if name.endswith(".jsonl") else name + ".jsonl")
    with open(name) as f:
        lines = [line.rstrip("\n") for line in f if line.strip()]
    owners = []
    for line in lines:
        frame = json.loads(line)
        if frame.get("type") == "user" and frame.get("isReplay") and "origin" not in frame and frame.get("uuid"):
            owners.append(frame["uuid"])
    uuids = {}

    def take(message):
        k = len(uuids)
        if k < len(owners) and message.get("uuid"):
            uuids[owners[k]] = message["uuid"]
        elif k < len(owners):
            uuids[owners[k]] = owners[k]

    def emit(chunk):
        for line in chunk:
            for old, new in uuids.items():
                line = line.replace(old, new)
            frame = json.loads(line)
            if "session_id" in frame:
                frame["session_id"] = session_id
            if frame.get("subtype") == "task_started" and frame.get("task_id"):
                replayed_tasks[frame["task_id"]] = frame.get("tool_use_id")
            elif frame.get("subtype") == "task_notification":
                replayed_tasks.pop(frame.get("task_id"), None)
            send(frame)

    take(msg)
    position = 0
    for stop, seconds in pauses + [(len(lines), None)]:
        stop = max(position, min(stop, len(lines)))
        emit(lines[position:stop])
        position = stop
        if position >= len(lines):
            return
        if seconds is not None:
            time.sleep(seconds)
            continue
        while True:
            pending = read()
            if pending.get("type") == "control_request":
                answer_control(pending)
                # A settings request is answered and the replay stays paused; any other request,
                # an interrupt or a stop_task among them, moves it on.
                if pending["request"].get("subtype") in SETTINGS_SUBTYPES:
                    continue
                break
            if pending.get("type") == "user":
                take(pending)
                break


while True:
    msg = read()
    kind = msg.get("type")
    if kind == "control_request":
        answer_control(msg)
        continue
    if kind != "user":
        continue
    user_uuid = msg.get("uuid") or next_id("user")
    text = msg["message"]["content"][0]["text"]
    if text.startswith("replay "):
        replay(msg, text)
        continue
    record({"type": "user", "uuid": user_uuid, "message": {"role": "user", "content": text}})
    send({"type": "system", "subtype": "init", "cwd": os.getcwd(), "tools": ["Bash", "Read", "AskUserQuestion"],
          "mcp_servers": [], "model": "claude-fake", "permissionMode": current_mode, "apiKeySource": "none",
          "claude_code_version": "2.1.282", "capabilities": ["interrupt_receipt_v1", "interrupt_cancel_queued_v1"], "uuid": next_id("uuid")})
    send({"type": "system", "subtype": "session_state_changed", "state": "running", "uuid": next_id("uuid")})
    if "--replay-user-messages" in args:
        send({"type": "user", "message": msg["message"], "parent_tool_use_id": None, "uuid": user_uuid, "isReplay": True})
    if "crash" in text:
        log("crashing on request")
        os._exit(1)
    if text == "/context":
        # As Claude Code 2.1.282 answers a local command live: no inference, one synthetic message
        # carrying the output, the command echoed as a replayed user frame, and a zero-cost result.
        send({"type": "command_lifecycle", "command_uuid": user_uuid, "state": "started", "uuid": next_id("uuid")})
        message = {"id": next_id("msg"), "role": "assistant", "model": "<synthetic>",
                   "content": [{"type": "text", "text": "## Context Usage\n\n**Tokens:** 35.2k / 1m (4%)"}], "stop_reason": "end_turn"}
        send({"type": "assistant", "message": message, "parent_tool_use_id": None, "uuid": next_id("uuid")})
        send({"type": "user", "message": {"role": "user", "content": "<command-name>/context</command-name>"},
              "parent_tool_use_id": None, "uuid": user_uuid, "isReplay": True})
        result(user_uuid, text="## Context Usage\n\n**Tokens:** 35.2k / 1m (4%)")
        continue
    if "brokenstep" in text:
        # A Bash step whose command exits non-zero (is_error), then an API error that fails the turn.
        tool_use_id = next_id("toolu")
        message = {"id": next_id("msg"), "role": "assistant", "model": "claude-fake",
                   "content": [{"type": "tool_use", "id": tool_use_id, "name": "Bash", "input": {"command": "false"}}], "stop_reason": "tool_use"}
        send({"type": "assistant", "message": message, "parent_tool_use_id": None, "uuid": next_id("uuid"), "user_message_uuid": user_uuid})
        record({"type": "assistant", "uuid": next_id("uuid"), "message": message})
        tool_result = {"type": "tool_result", "tool_use_id": tool_use_id, "content": "Exit code 1", "is_error": True}
        send({"type": "user", "message": {"role": "user", "content": [tool_result]}, "parent_tool_use_id": None, "uuid": next_id("uuid")})
        record({"type": "user", "uuid": next_id("uuid"), "message": {"role": "user", "content": [tool_result]}})
        message = {"id": next_id("msg"), "role": "assistant", "model": "<synthetic>",
                   "content": [{"type": "text", "text": "API Error: 529 Overloaded"}], "stop_reason": "stop_sequence"}
        send({"type": "assistant", "message": message, "error": "server_error", "is_api_error_message": True,
              "parent_tool_use_id": None, "uuid": next_id("uuid"), "user_message_uuid": user_uuid})
        result(user_uuid, is_error=True, text="API Error: 529 Overloaded", terminal_reason="api_error")
        continue
    if "fail" in text:
        message = {"id": next_id("msg"), "role": "assistant", "model": "<synthetic>",
                   "content": [{"type": "text", "text": "Failed to authenticate: OAuth session expired"}], "stop_reason": "stop_sequence"}
        send({"type": "assistant", "message": message, "error": "authentication_failed", "is_api_error_message": True,
              "parent_tool_use_id": None, "uuid": next_id("uuid"), "user_message_uuid": user_uuid})
        result(user_uuid, is_error=True, text="Failed to authenticate: OAuth session expired", terminal_reason="api_error")
        continue
    if "hang" in text:
        message_id = next_id("msg")
        send({"type": "stream_event", "event": {"type": "message_start", "message": {"id": message_id, "role": "assistant", "content": []}},
              "parent_tool_use_id": None, "user_message_uuid": user_uuid})
        send({"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
              "parent_tool_use_id": None, "user_message_uuid": user_uuid})
        send({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Counting 1"}},
              "parent_tool_use_id": None, "user_message_uuid": user_uuid})
        while True:
            pending = read()
            if pending.get("type") == "control_request" and pending["request"].get("subtype") == "interrupt":
                send({"type": "control_response", "response": {"subtype": "success", "request_id": pending["request_id"],
                                                               "response": {"still_queued": 0, "cancelled": True}}})
                break
        # As Claude Code 2.1.282 does live: a requested stop is an error result with reason aborted_streaming.
        result(user_uuid, is_error=True, text="Counting 1", terminal_reason="aborted_streaming", subtype="error_during_execution")
        continue
    if "subagent" in text:
        # The recorded frames in order, less its `system/init` (this fake sent its own above). A frame
        # that names a parent call is a sub-agent's; its lines are not in the session's transcript.
        recording = os.path.join(os.path.dirname(os.path.abspath(__file__)), "subagent-run.jsonl")
        with open(recording) as f:
            for line in f:
                frame = json.loads(line)
                if frame.get("type") == "system" and frame.get("subtype") == "init":
                    continue
                if "session_id" in frame:
                    frame["session_id"] = session_id
                send(frame)
                if frame.get("type") in ("assistant", "user") and not frame.get("parent_tool_use_id"):
                    record({"type": frame["type"], "uuid": frame.get("uuid") or next_id("uuid"), "message": frame["message"]})
        continue
    reply = "Hello from fake Claude."
    if "exitplan" in text:
        # An approved ExitPlanMode call: Claude Code leaves plan mode by itself, for the mode the text's
        # last word names (else default), and says so only in a status frame; nobody sent
        # set_permission_mode. Outside plan mode the call changes nothing.
        words = text.split()
        target = words[-1] if words[-1] in VALID_MODES else "default"
        tool_use_id = next_id("toolu")
        message = {"id": next_id("msg"), "role": "assistant", "model": "claude-fake",
                   "content": [{"type": "tool_use", "id": tool_use_id, "name": "ExitPlanMode", "input": {"plan": "1. Write the file."}}],
                   "stop_reason": "tool_use"}
        send({"type": "assistant", "message": message, "parent_tool_use_id": None, "uuid": next_id("uuid"), "user_message_uuid": user_uuid})
        record({"type": "assistant", "uuid": next_id("uuid"), "message": message})
        if current_mode == "plan":
            current_mode = target
            send({"type": "system", "subtype": "status", "status": None, "permissionMode": current_mode, "uuid": next_id("uuid")})
        tool_result = {"type": "tool_result", "tool_use_id": tool_use_id, "content": "User has approved your plan.", "is_error": False}
        send({"type": "user", "message": {"role": "user", "content": [tool_result]}, "parent_tool_use_id": None, "uuid": next_id("uuid")})
        record({"type": "user", "uuid": next_id("uuid"), "message": {"role": "user", "content": [tool_result]}})
        reply = "Leaving plan mode."
    if "tool" in text:
        request_id = next_id("req")
        tool_use_id = next_id("toolu")
        # As 2.1.282 suggests live: the exact command for a settings file, and a mode change.
        # A bypass and a wider directory are offered too: the adapter must send neither.
        bypass = {"type": "setMode", "mode": "bypassPermissions", "destination": "session"}
        if "modeonly" in text:
            suggestions = [bypass]
        elif "suggested" not in text:
            suggestions = []
        else:
            suggestions = [bypass,
                {"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "ls -la"}], "behavior": "allow", "destination": "localSettings"},
                {"type": "setMode", "mode": "acceptEdits", "destination": "session"},
                {"type": "addDirectories", "directories": ["/"], "destination": "session"}]
        send({"type": "control_request", "request_id": request_id, "request": {"subtype": "can_use_tool", "tool_name": "Bash",
              "input": {"command": "ls -la", "description": "List files"}, "tool_use_id": tool_use_id, "permission_suggestions": suggestions,
              "decision_reason": None}})
        response = wait_control_response(request_id)
        behavior = (response.get("response") or {}).get("behavior")
        granted = (response.get("response") or {}).get("updatedPermissions")
        if "quiet" in text:
            # As 2.1.282 runs live: nothing is sent between the answer and the tool's result.
            time.sleep(2)
        else:
            send({"type": "system", "subtype": "session_state_changed", "state": "running", "uuid": next_id("uuid")})
        message = {"id": next_id("msg"), "role": "assistant", "model": "claude-fake",
                   "content": [{"type": "tool_use", "id": tool_use_id, "name": "Bash", "input": {"command": "ls -la"}}], "stop_reason": "tool_use"}
        send({"type": "assistant", "message": message, "parent_tool_use_id": None, "uuid": next_id("uuid"), "user_message_uuid": user_uuid})
        record({"type": "assistant", "uuid": next_id("uuid"), "message": message})
        if behavior == "allow":
            tool_result = {"type": "tool_result", "tool_use_id": tool_use_id, "content": [{"type": "text", "text": json.dumps(granted) if granted else "total 0\n"}], "is_error": False}
            reply = "The directory is empty."
        else:
            tool_result = {"type": "tool_result", "tool_use_id": tool_use_id, "content": "User declined", "is_error": True}
            reply = "I could not run the command."
        send({"type": "user", "message": {"role": "user", "content": [tool_result]}, "parent_tool_use_id": None, "uuid": next_id("uuid")})
        record({"type": "user", "uuid": next_id("uuid"), "message": {"role": "user", "content": [tool_result]}})
    def task_tool(name, tool_input, output):
        # A task tool as 2.1.x sends it: the use in an assistant frame, the result in a user frame.
        # Unique across launches, as real ids are: a restarted fake counts from one again.
        tool_use_id = "%s_%d" % (next_id("toolu"), os.getpid())
        message = {"id": next_id("msg"), "role": "assistant", "model": "claude-fake",
                   "content": [{"type": "tool_use", "id": tool_use_id, "name": name, "input": tool_input}], "stop_reason": "tool_use"}
        send({"type": "assistant", "message": message, "parent_tool_use_id": None, "uuid": next_id("uuid"), "user_message_uuid": user_uuid})
        record({"type": "assistant", "uuid": next_id("uuid"), "message": message})
        tool_result = {"type": "tool_result", "tool_use_id": tool_use_id, "content": output, "is_error": False}
        send({"type": "user", "message": {"role": "user", "content": [tool_result]}, "parent_tool_use_id": None, "uuid": next_id("uuid")})
        record({"type": "user", "uuid": next_id("uuid"), "message": {"role": "user", "content": [tool_result]}})
    if "todo" in text:
        task_tool("TodoWrite", {"todos": [{"content": "Read", "status": "completed", "activeForm": "Reading"},
                                          {"content": "Write", "status": "in_progress", "activeForm": "Writing"}]},
                  "Todos have been modified successfully")
    if "tasklist" in text:
        task_tool("TaskCreate", {"subject": "Read", "description": "Read it", "activeForm": "Reading"}, "Task #1 created successfully: Read")
        task_tool("TaskCreate", {"subject": "Write", "description": "Write it", "activeForm": "Writing"}, "Task #2 created successfully: Write")
        task_tool("TaskUpdate", {"taskId": "1", "status": "in_progress"}, "Updated task #1 status")
    if "advance" in text:
        task_tool("TaskUpdate", {"taskId": "1", "status": "completed"}, "Updated task #1 status")
    if "question" in text:
        request_id = next_id("req")
        questions = [{"question": "Which color?", "header": "Color", "options": [{"label": "red", "description": "warm"},
                                                                                  {"label": "blue", "description": "cool"}], "multiSelect": False}]
        send({"type": "control_request", "request_id": request_id, "request": {"subtype": "can_use_tool", "tool_name": "AskUserQuestion",
              "input": {"questions": questions}, "tool_use_id": next_id("toolu"), "permission_suggestions": [], "decision_reason": None}})
        response = wait_control_response(request_id)
        answers = ((response.get("response") or {}).get("updatedInput") or {}).get("answers") or {}
        reply = "You chose %s." % (answers.get("Which color?") or "nothing")
    if "elicitation" in text:
        request_id = next_id("req")
        send({"type": "control_request", "request_id": request_id, "request": {"subtype": "elicitation", "message": "Enter a token",
              "requestedSchema": {"type": "object", "properties": {}}}})
        response = wait_control_response(request_id)
        reply = "Elicitation answered with %s." % json.dumps(response.get("response") or response.get("error"), sort_keys=True)
    stream_text(user_uuid, reply)
    result(user_uuid, text=reply)
