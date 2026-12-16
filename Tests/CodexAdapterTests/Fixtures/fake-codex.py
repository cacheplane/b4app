#!/usr/bin/env python3
"""A stand-in for `codex app-server` used by fixture tests. It speaks the same NDJSON JSON-RPC
shapes as codex-cli 0.166.0 for the handful of methods the adapter uses, and scripts its behavior
from the turn text: "approve" asks for a command approval, "permissions" asks for a permissions
grant, "question" asks a user question, "hang" waits for turn/interrupt (and takes a turn/steer),
"partial" streams part of a reply and then waits for turn/interrupt without completing it (as the
real server does when a reply is stopped; with "emptied" too, the interrupt completes the item with
no text), "crash" exits mid-turn. "replay <name>" replays Fixtures/<name>.jsonl (every line but
`thread/started`, the recording's root thread id mapped to the request's; a recorded `turn/steer`
waits for the client's and is answered as recorded, the steer recordings' mode), "subagent" starts a
sub-agent that outlives the turn and ends on a turn/interrupt naming its turn (with "approve" it also asks a command approval from the agent's thread), "noturn"
with it leaves the agent without a turn of its own, "late start" answers nothing until the RPC times
out and then starts the turn, "unsent"
completes the sent turn and then runs a second turn nobody sent. FAKE_CODEX_TURN_FAIL_ONCE=1 refuses
the first turn/start.
"background" starts a command and waits for turn/interrupt, which (as in 0.166) leaves the command
running as a background terminal; "leave" starts one and completes the turn with it still running.
Never run in place of the real server for anything the docs call live-tested."""
import json
import os
import sys
import time

if len(sys.argv) > 1 and sys.argv[1] == "--version":
    print("codex-cli 0.165.0" if os.environ.get("FAKE_CODEX_DISCOVERY") == "old" else "codex-cli 0.166.0")
    sys.exit(0)
if len(sys.argv) < 2 or sys.argv[1] != "app-server":
    sys.stderr.write("fake-codex: unsupported arguments\n")
    sys.exit(2)

pidfile = os.environ.get("FAKE_CODEX_PIDFILE")
if pidfile:
    with open(pidfile, "w") as f:
        f.write(str(os.getpid()))


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def log(text):
    sys.stderr.write("fake-codex: " + text + "\n")
    sys.stderr.flush()


def read():
    line = sys.stdin.readline()
    if not line:
        if os.environ.get("FAKE_CODEX_SLOW_BUSY"):
            time.sleep(4)
        if os.environ.get("FAKE_CODEX_BAD_TRAILER"):
            print("invalid-trailer", flush=True)
        log("stdin closed; exiting")
        sys.exit(0)
    msg = json.loads(line)
    log("<- " + line.strip())
    record_params(msg)
    return msg


def record_params(msg):
    # FAKE_CODEX_PARAMS=<file>: one {"method", "params"} JSON line per client request, so tests can
    # assert what the adapter sent. Unset, nothing is written.
    path = os.environ.get("FAKE_CODEX_PARAMS")
    if path and msg.get("method"):
        with open(path, "a") as f:
            f.write(json.dumps({"method": msg["method"], "params": msg.get("params")}) + "\n")


def wait_response(req_id, waiting_thread=None):
    while True:
        msg = read()
        if msg.get("id") == req_id and "method" not in msg:
            return msg
        # The real app-server keeps answering reads while a request of its own is open: the adapter
        # refetches rate limits after a turn, and the coordinator reads threads to refresh the list.
        method = msg.get("method")
        if method == "account/rateLimits/read":
            allowed = os.environ.get("FAKE_CODEX_BLOCKED") != "1"
            send({"id": msg["id"], "result": {"rateLimits": rate_limits(), "ordinaryUsageAllowed": allowed}})
            continue
        if method == "thread/read":
            thread_id = msg["params"]["threadId"]
            record = thread_record(thread_id, loaded.get(thread_id, os.environ.get("FAKE_CODEX_CWD", "/tmp")))
            if thread_id == waiting_thread:
                record["status"] = {"type": "active", "activeFlags": ["waitingOnApproval"]}
            elif hanging and hanging[0] == thread_id:
                record["status"] = {"type": "active", "activeFlags": []}
            send({"id": msg["id"], "result": {"thread": record}})
            continue
        log("ignoring message while waiting for response %s" % req_id)


def notify(method, params):
    send({"method": method, "params": params})


def thread_record(thread_id, cwd, name=None):
    return {
        "id": thread_id, "sessionId": thread_id, "cwd": cwd, "name": name, "preview": "",
        "status": {"type": "idle"}, "turns": [], "modelProvider": "openai", "model": "gpt-fake",
        "createdAt": 1, "updatedAt": 1, "ephemeral": False, "cliVersion": "0.166.0", "source": "appServer",
        "projectId": None,
    }


def stream_message(thread_id, turn_id, text, phase=None, item_id=None):
    item_id = item_id or "item_%s_msg" % turn_id

    def message(body):
        # As the app-server sends it: `phase` on both the started and the completed item.
        item = {"id": item_id, "type": "agentMessage", "text": body}
        if phase:
            item["phase"] = phase
        return item

    notify("item/started", {"threadId": thread_id, "turnId": turn_id, "item": message(""), "startedAtMs": 1})
    half = max(1, len(text) // 2)
    for piece in (text[:half], text[half:]):
        if piece:
            notify("item/agentMessage/delta", {"threadId": thread_id, "turnId": turn_id, "itemId": item_id, "delta": piece})
    notify("item/completed", {"threadId": thread_id, "turnId": turn_id, "item": message(text), "completedAtMs": 2})


finished = {}


def rate_limits():
    # The plan windows the tests pin: 62% of the 5-hour window, 31% of the week.
    now = int(time.time())
    return {"limitId": "codex", "planType": "pro", "rateLimitReachedType": None, "credits": None,
            "primary": {"usedPercent": 62, "windowDurationMins": 300, "resetsAt": now + 8040},
            "secondary": {"usedPercent": 31, "windowDurationMins": 10080, "resetsAt": now + 300000}}


def finish_turn(thread_id, turn_id, status, error=None):
    finished.setdefault(thread_id, []).append((turn_id, status))
    notify("turn/completed", {"threadId": thread_id,
                              "turn": {"id": turn_id, "status": status, "items": [], "error": error}})
    notify("thread/status/changed", {"threadId": thread_id, "status": {"type": "idle"}})
    # Sparse, as the real one is: one window, no plan, no ordinaryUsageAllowed.
    notify("account/rateLimits/updated", {"rateLimits": {"limitId": "codex", "primary": rate_limits()["primary"]}})


turn_counter = 0
thread_counter = 0
steer_counter = 0
# Real runtimes mint unique ids across restarts; a restarted fixture would reuse thr_1 and turn_1,
# so tests that restart it pass a prefix.
ID_PREFIX = os.environ.get("FAKE_CODEX_ID_PREFIX", "")
loaded = {}
deleted = set()
hanging = None
compacting = False
experimental = False
# Background terminals by thread: {"itemId", "processId", "command"}, as `thread/backgroundTerminals/list`.
terminals = {}
# Sub-agents that outlive their turn, by the agent's current turn id.
agents = {}
fail_turn_once = os.environ.get("FAKE_CODEX_TURN_FAIL_ONCE") == "1"
FIXTURES = os.path.dirname(os.path.abspath(__file__))


def start_command(thread_id, turn_id, command):
    item_id = "exec-%s" % turn_id
    notify("item/started", {"threadId": thread_id, "turnId": turn_id, "startedAtMs": 1,
                            "item": {"id": item_id, "type": "commandExecution", "command": command, "cwd": "/tmp",
                                     "status": "inProgress", "commandActions": []}})
    terminals.setdefault(thread_id, []).append(
        {"itemId": item_id, "processId": "p-%s" % turn_id, "command": command, "cwd": "/tmp",
         "osPid": None, "cpuPercent": None, "rssKb": None})



def agent_activity(agent, kind):
    return {"type": "subAgentActivity", "id": "activity-%s-%s" % (kind, agent["thread"]), "kind": kind,
            "agentThreadId": agent["thread"], "agentPath": "/root/worker", "model": None,
            "reasoningEffort": None}


def start_subagent(thread_id, turn_id, approve, child_turn_started=True):
    """An agent that outlives the parent's turn: the parent completes, the agent waits for an interrupt."""
    child_thread = "thr_agent_%s" % turn_id
    child_turn = "turn_agent_%s" % turn_id
    agent = {"thread": child_thread, "parent": thread_id, "root": turn_id}
    agents[child_turn] = agent
    activity = agent_activity(agent, "started")
    notify("item/started", {"threadId": thread_id, "turnId": turn_id, "item": activity, "startedAtMs": 1})
    notify("item/completed", {"threadId": thread_id, "turnId": turn_id, "item": activity, "completedAtMs": 2})
    if child_turn_started:
        notify("turn/started", {"threadId": child_thread, "turn": {"id": child_turn, "rootTurnId": turn_id,
                                                                    "status": "inProgress", "items": [], "error": None}})
    notify("item/started", {"threadId": child_thread, "turnId": child_turn, "startedAtMs": 1,
                            "item": {"id": "exec-child", "type": "commandExecution", "command": "sleep 60",
                                     "cwd": "/tmp", "status": "inProgress", "commandActions": []}})
    if approve:
        send({"id": 21, "method": "item/commandExecution/requestApproval",
              "params": {"threadId": child_thread, "turnId": child_turn, "itemId": "item_child_cmd",
                         "command": "ls -la", "cwd": "/tmp", "reason": None, "environmentId": "env_1",
                         "startedAtMs": 1}})
    finish_turn(thread_id, turn_id, "completed")


def wait_request(method):
    """Reads until the client sends `method`, answering the reads it may make meanwhile; returns it."""
    while True:
        msg = read()
        if msg.get("method") == method and "id" in msg:
            return msg
        if msg.get("method") == "account/rateLimits/read":
            send({"id": msg["id"], "result": {"rateLimits": rate_limits(), "ordinaryUsageAllowed": True}})
            continue
        if msg.get("method") == "thread/read":
            thread_id = msg["params"]["threadId"]
            send({"id": msg["id"], "result": {"thread": thread_record(thread_id, loaded.get(thread_id, os.environ.get("FAKE_CODEX_CWD", "/tmp")))}})
            continue
        log("ignoring %s while waiting for %s" % (msg.get("method"), method))


def replay(req_id, thread_id, name):
    """Replays a recording: its notifications in order, ~20 ms apart, its root thread id mapped to
    the request's. A recorded `turn/steer` (the steer recordings) waits for the client's own
    `turn/steer` and answers it as recorded; the recording's `clientUserMessageId` is then mapped to
    the client's in what follows. After a recorded "no active turn to steer", the next `turn/started`
    waits for the client's fallback `turn/start` and answers it with that turn's id."""
    with open(os.path.join(FIXTURES, name + ".jsonl")) as f:
        lines = [json.loads(line) for line in f if line.strip()]
    first = next(l for l in lines if l.get("method") == "turn/started")
    root_thread = first["params"]["threadId"]
    root_turn = first["params"]["turn"]["id"]
    send({"id": req_id, "result": {"turn": {"id": root_turn, "status": "inProgress", "items": [], "error": None}}})
    mapped = [(json.dumps(root_thread), json.dumps(thread_id))]
    fallback = False

    def mapping(value):
        text = json.dumps(value)
        for old, new in mapped:
            text = text.replace(old, new)
        return json.loads(text)

    for line in lines:
        if line.get("method") == "thread/started":
            continue
        if line.get("request") == "turn/steer":
            steer = wait_request("turn/steer")
            if "error" in line:
                send({"id": steer["id"], "error": line["error"]})
                fallback = line["error"].get("message") == "no active turn to steer"
            else:
                recorded_client = line["params"].get("clientUserMessageId")
                client = steer["params"].get("clientUserMessageId")
                if recorded_client and client:
                    mapped.append((json.dumps(recorded_client), json.dumps(client)))
                send({"id": steer["id"], "result": line["result"]})
            continue
        if "request" in line:
            continue
        if fallback and line.get("method") == "turn/started":
            fallback = False
            start = wait_request("turn/start")
            send({"id": start["id"], "result": {"turn": {"id": line["params"]["turn"]["id"], "status": "inProgress",
                                                         "items": [], "error": None}}})
        send(mapping(line))
        time.sleep(0.02)


while True:
    msg = read()
    method = msg.get("method")
    req_id = msg.get("id")
    params = msg.get("params") or {}
    if method == "initialize" and os.environ.get("FAKE_CODEX_DISCOVERY") == "handshake":
        send({"id": req_id, "error": {"code": -32601, "message": "SECRET_SENTINEL"}})
        continue
    if method == "initialize":
        experimental = bool((params.get("capabilities") or {}).get("experimentalApi"))
        send({"id": req_id, "result": {"userAgent": "fake-codex/0.166.0", "codexHome": "/tmp/fake-codex",
                                       "platformFamily": "unix", "platformOs": "macos"}})
        notify("account/updated", {"authMode": "chatgpt", "planType": "plus"})
    elif method == "initialized":
        pass
    elif method == "thread/list":
        mode = os.environ.get("FAKE_CODEX_DISCOVERY", "single")
        cursor = params.get("cursor")
        def candidate(index, **overrides):
            item = {"id": "external_%s" % index, "sessionId": "different", "source": "cli",
                    "cwd": os.environ.get("FAKE_CODEX_CWD", "/tmp"), "ephemeral": False,
                    "updatedAt": 1700000001, "name": "Project", "status": {"type": "notLoaded"},
                    "preview": "SECRET_SENTINEL", "path": "SECRET_SENTINEL", "turns": ["SECRET_SENTINEL"]}
            item.update(overrides)
            return item
        page = {"data": [candidate(1)], "nextCursor": None}
        if mode == "unsupported" or (mode == "lateFailure" and cursor):
            send({"id": req_id, "error": {"code": -32601, "message": "SECRET_SENTINEL"}})
            continue
        if mode == "pause":
            marker = os.environ["FAKE_CODEX_SCAN_MARKER"]
            with open(marker, "w"):
                pass
            while os.path.exists(marker):
                time.sleep(0.02)
        if mode == "stall":
            time.sleep(5)
        if mode == "conflicts":
            page = {"data": [candidate(1), candidate(2)], "nextCursor": "page"} if not cursor else {
                "data": [candidate(1, status={"type":"active"}), candidate(2, cwd="/different")]}
        if mode == "changed":
            os.environ["FAKE_CODEX_EMAIL"] = "other@example.com"
        elif mode == "badPage":
            page["data"] = "SECRET_SENTINEL"
        elif mode == "badCursor":
            page["nextCursor"] = 1
        elif mode in ("paged", "repeated", "lateFailure"):
            if cursor is None:
                page = {"data": [candidate(2, status={"type": "active"}), candidate(1),
                                 candidate(5, parentThreadId="parent"), candidate(6, ephemeral=True),
                                 candidate(7, source="subAgent"), candidate("../bad"), {"id":"bad"}],
                        "nextCursor": "opaque"}
            else:
                page = {"data": [candidate(1), candidate(3, status={"type": "idle"})],
                        "nextCursor": "opaque" if mode == "repeated" else None}
        elif mode in ("sparse", "full"):
            offset = int(cursor or 0)
            end = offset + (50 if mode == "full" else 1)
            page = {"data": [candidate(i) for i in range(offset, end)], "nextCursor": str(end)}
        send({"id": req_id, "result": page})
    elif method == "account/read":
        send({"id": req_id, "result": {"account": {"type": "chatgpt", "email": os.environ.get("FAKE_CODEX_EMAIL", "owner@example.com"),
                                                   "planType": "plus", "workspaceName": None},
                                       "requiresOpenaiAuth": True}})
    elif method == "account/rateLimits/read":
        allowed = os.environ.get("FAKE_CODEX_BLOCKED") != "1"
        send({"id": req_id, "result": {"rateLimits": rate_limits(), "ordinaryUsageAllowed": allowed}})
    elif method == "model/list":
        if os.environ.get("FAKE_CODEX_NO_MODEL_LIST") == "1":
            send({"id": req_id, "error": {"code": -32601, "message": "unknown method model/list"}})
        else:
            send({"id": req_id, "result": {"data": [
                {"id": "gpt-fake", "model": "gpt-fake", "displayName": "GPT Fake", "description": "",
                 "hidden": False, "isDefault": True, "defaultReasoningEffort": "medium",
                 "supportedReasoningEfforts": []}]}})
    elif method == "account/login/start":
        send({"id": req_id, "result": {"type": "chatgpt", "authUrl": "https://auth.example/login?state=1",
                                       "loginId": "login_1"}})
    elif method == "thread/start" and os.environ.get("FAKE_CODEX_START_FAIL"):
        # FAKE_CODEX_START_FAIL=1 refuses every thread/start; =write first leaves a file in its cwd.
        if os.environ["FAKE_CODEX_START_FAIL"] == "write" and params.get("cwd"):
            with open(os.path.join(params["cwd"], "left-behind.txt"), "w") as f:
                f.write("written before the start failed\n")
        send({"id": req_id, "error": {"code": -32603, "message": "thread/start failed"}})
    elif method == "thread/start":
        thread_counter += 1
        thread_id = "thr_%s%d" % (ID_PREFIX, thread_counter)
        cwd = params.get("cwd") or "/tmp"
        loaded[thread_id] = cwd
        notify("thread/started", {"thread": thread_record(thread_id, cwd)})
        send({"id": req_id, "result": {"thread": thread_record(thread_id, cwd), "model": "gpt-fake",
                                       "modelProvider": "openai", "cwd": cwd, "approvalPolicy": "on-request",
                                       "approvalsReviewer": "user", "sandbox": {"type": "workspaceWrite"}}})
    elif method == "thread/resume":
        thread_id = params["threadId"]
        if thread_id == "thr_missing":
            send({"id": req_id, "error": {"code": -32600, "message": "thread thr_missing not found"}})
        elif thread_id == "thr_archived" and not os.path.exists(os.environ.get("FAKE_CODEX_UNARCHIVED_FILE", "")):
            gate = os.environ.get("FAKE_CODEX_ARCHIVED_RELEASE")
            if gate:
                deadline = time.monotonic() + 60
                while not os.path.exists(gate) and time.monotonic() < deadline:
                    time.sleep(0.01)
            send({"id": req_id, "error": {"code": -32600, "message":
                "session thr_archived is archived. Run `codex unarchive thr_archived` to unarchive it first."}})
        elif thread_id == "thr_config_missing":
            send({"id": req_id, "error": {"code": -32600, "message": "configuration file not found"}})
        elif thread_id == "thr_busy":
            # Codex 0.166's wording when another process holds the thread's writer lock.
            send({"id": req_id, "error": {"code": -32600, "message":
                "thread thr_busy already has an active writer"}})
        elif thread_id == "thr_resume_fault":
            send({"id": req_id, "error": {"code": -32603, "message": "failed to read session: permission denied"}})
        else:
            if thread_id == "thr_race":
                time.sleep(0.3)
            cwd = params.get("cwd") or loaded.get(thread_id) or os.environ.get("FAKE_CODEX_CWD", "/tmp")
            loaded[thread_id] = cwd
            record = thread_record(thread_id, cwd, name="Resumed thread")
            if thread_id == "thr_active":
                record["status"] = {"type": "active", "activeFlags": ["waitingOnApproval"]}
            if thread_id == "thr_wrong_resume_id":
                record["id"] = "another"
            if thread_id == "thr_conflict":
                cwd = "/"
            send({"id": req_id, "result": {"thread": record,
                                           "model": "gpt-fake", "modelProvider": "openai", "cwd": cwd,
                                           "approvalPolicy": "on-request", "approvalsReviewer": "user",
                                           "sandbox": {"type": "workspaceWrite"}}})
    elif method == "thread/delete":
        # codex-cli 0.166.0: `{ threadId }` -> `{}`. Older builds have no such method.
        thread_id = params.get("threadId")
        if os.environ.get("FAKE_CODEX_NO_DELETE") == "1":
            send({"id": req_id, "error": {"code": -32601, "message": "unknown method thread/delete"}})
        elif os.environ.get("FAKE_CODEX_DELETE_INVALID") == "1":
            # FAKE_CODEX_DELETE_INVALID=1: invalid params that say nothing about the thread being gone.
            send({"id": req_id, "error": {"code": -32602, "message": "invalid params: threadId"}})
        elif thread_id == "thr_no_rollout":
            # codex-cli 0.166.0 for a thread it keeps no rollout of (seen live, 2026-11-02).
            send({"id": req_id, "error": {"code": -32600, "message": "no rollout found for thread id %s" % thread_id}})
        elif thread_id == "thr_missing" or thread_id in deleted:
            send({"id": req_id, "error": {"code": -32602, "message": "thread %s not found" % thread_id}})
        else:
            deleted.add(thread_id)
            loaded.pop(thread_id, None)
            send({"id": req_id, "result": {}})
    elif method == "thread/read":
        thread_id = params["threadId"]
        status = {"type": "active", "activeFlags": []} if hanging and hanging[0] == thread_id else {"type": "idle"}
        record = thread_record(thread_id, loaded.get(thread_id, os.environ.get("FAKE_CODEX_CWD", "/tmp")))
        if os.environ.get("FAKE_CODEX_SLOW_BUSY"):
            time.sleep(1.25)
            status = {"type": "active", "activeFlags": []}
        record["status"] = status
        send({"id": req_id, "result": {"thread": record}})
    elif method == "thread/turns/list":
        thread_id = params["threadId"]
        turns = [{"id": "turn_h1", "status": "completed", "error": None, "items": [
            {"id": "u_h1", "type": "userMessage", "content": [{"type": "text", "text": "earlier question"}]},
            {"id": "a_h1", "type": "agentMessage", "text": "earlier answer", "phase": "final_answer"},
        ]}]
        turns += [{"id": t, "status": s, "error": None, "items": []} for (t, s) in finished.get(thread_id, [])]
        if params.get("sortDirection") == "desc":
            turns = list(reversed(turns))[: params.get("limit") or 50]
        page = {"data": turns, "nextCursor": None}
        if thread_id.startswith("thr_count_"):
            count = int(thread_id.split("_")[-1])
            offset = int(params.get("cursor", "0"))
            end = min(offset + 200, count)
            page["data"] = [{"id": "t%d" % i, "status": "completed", "items": [
                {"type": "agentMessage", "text": str(i), "id": "msg_%d" % i}
            ]} for i in range(offset, end)]
            page["nextCursor"] = str(end) if end < count else None
        elif thread_id == "thr_endless":
            offset = int(params.get("cursor", "0"))
            turns[0]["id"] = "t%d" % offset
            page["nextCursor"] = str(offset + 1)
        elif thread_id == "thr_paged":
            offset = 200 if params.get("cursor") == "next" else 0
            page["data"] = [{"id": "t%d" % i, "status": "completed", "items": [
                {"type": "agentMessage", "text": str(i), "id": "msg_%d" % i}
            ]} for i in range(offset, min(offset + 200, 201))]
            page["data"][-1]["items"].append({"id": "event%d" % offset, "type": "subAgentActivity",
                                              "kind": "completed" if offset else "started", "agentThreadId": "child"})
            page["nextCursor"] = None if offset else "next"
        elif thread_id == "thr_unfinished":
            turns[0]["status"] = "inProgress"
        elif thread_id == "thr_missing_cursor":
            del page["nextCursor"]
        elif thread_id == "thr_bad_cursor":
            page["nextCursor"] = 3
        elif thread_id in ("thr_summary", "thr_not_loaded"):
            turns[0]["itemsView"] = "summary" if thread_id == "thr_summary" else "notLoaded"
        elif thread_id == "thr_bad_content":
            turns[0]["items"][0]["content"] = [None]
        elif thread_id == "thr_bad_item":
            turns[0]["items"].append({})
        elif thread_id == "thr_bad_turn":
            turns.append({"id": "bad", "status": "completed"})
        elif thread_id in ("thr_loop", "thr_empty_tail", "thr_no_data"):
            if not params.get("cursor"):
                page["nextCursor"] = "next"
            elif thread_id == "thr_loop":
                turns[0]["id"] = "another"
                page["nextCursor"] = "next"
            elif thread_id == "thr_empty_tail":
                page["data"] = []
            else:
                del page["data"]
        send({"id": req_id, "result": page})
    elif method == "turn/start":
        thread_id = params["threadId"]
        if thread_id not in loaded:
            send({"id": req_id, "error": {"code": -32600, "message": "thread %s is not loaded" % thread_id}})
            continue
        text = params["input"][0]["text"]
        if fail_turn_once:
            fail_turn_once = False
            send({"id": req_id, "error": {"code": -32603, "message": "turn/start refused once"}})
            continue
        if text.startswith("replay "):
            replay(req_id, thread_id, text.split(None, 1)[1].strip())
            continue
        if "swallow" in text:
            # Lost request: no acknowledgement, nothing started. The adapter must report an unknown
            # submission and nothing may be re-sent.
            log("swallowing turn/start")
            continue
        turn_counter += 1
        turn_id = "turn_%s%d" % (ID_PREFIX, turn_counter)
        if "late start" in text:
            time.sleep(1.5)
        elif "late ack" not in text:
            send({"id": req_id, "result": {"turn": {"id": turn_id, "status": "inProgress", "items": [], "error": None}}})
        # "late ack": the turn runs and its notifications flow, but the RPC response is lost.
        notify("turn/started", {"threadId": thread_id, "turn": {"id": turn_id, "status": "inProgress", "items": [], "error": None}})
        if "subagent" in text:
            start_subagent(thread_id, turn_id, "approve" in text, "noturn" not in text)
            continue
        if "crash" in text:
            log("crashing on request")
            os._exit(1)
        if "partial" in text:
            item_id = "item_%s_msg" % turn_id
            notify("item/started", {"threadId": thread_id, "turnId": turn_id,
                                    "item": {"id": item_id, "type": "agentMessage", "text": ""}, "startedAtMs": 1})
            for piece in ("Partial reply ", "so far"):
                notify("item/agentMessage/delta",
                       {"threadId": thread_id, "turnId": turn_id, "itemId": item_id, "delta": piece})
            hanging = (thread_id, turn_id, item_id if "emptied" in text else None)
            continue
        if "hang" in text:
            hanging = (thread_id, turn_id)
            compacting = "compacting" in text
            continue
        if "background" in text:
            start_command(thread_id, turn_id, "sleep 60")
            hanging = (thread_id, turn_id)
            continue
        if "leave" in text:
            start_command(thread_id, turn_id, "npm run dev")
        reply = "Hello from fake Codex."
        if "approve" in text:
            send({"id": 7, "method": "item/commandExecution/requestApproval",
                  "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "item_cmd", "command": "ls -la",
                             "cwd": "/tmp", "reason": None, "environmentId": "env_1", "startedAtMs": 1}})
            response = wait_response(7, thread_id)
            decision = (response.get("result") or {}).get("decision")
            notify("serverRequest/resolved", {"threadId": thread_id, "requestId": 7})
            status = "completed" if decision in ("accept", "acceptForSession") else "declined"
            notify("item/completed", {"threadId": thread_id, "turnId": turn_id, "completedAtMs": 3,
                                      "item": {"id": "item_cmd", "type": "commandExecution", "command": "ls -la",
                                               "cwd": "/tmp", "status": status, "exitCode": 0 if status == "completed" else None,
                                               "aggregatedOutput": "total 0\n" if status == "completed" else None,
                                               "commandActions": []}})
            reply = "Command %s." % status
        if "permissions" in text:
            send({"id": 8, "method": "item/permissions/requestApproval",
                  "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "item_perm", "cwd": "/tmp",
                             "permissions": {"network": {"enabled": True}}, "reason": "needs network", "startedAtMs": 1}})
            response = wait_response(8, thread_id)
            notify("serverRequest/resolved", {"threadId": thread_id, "requestId": 8})
            reply = "Permissions answered with %s." % json.dumps(response.get("result") or response.get("error"), sort_keys=True)
        if "question" in text:
            send({"id": 9, "method": "item/tool/requestUserInput",
                  "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "item_q", "isBlocking": True,
                             "questions": [{"id": "color", "header": "Color", "question": "Which color?",
                                            "options": [{"label": "red", "description": "warm"}, {"label": "blue", "description": "cool"}]}]}})
            response = wait_response(9, thread_id)
            notify("serverRequest/resolved", {"threadId": thread_id, "requestId": 9})
            answers = ((response.get("result") or {}).get("answers") or {}).get("color", {}).get("answers", [])
            reply = "You chose %s." % (answers[0] if answers else "nothing")
        if "signout" in text:
            finish_turn(thread_id, turn_id, "failed", {"message": "401 Unauthorized: token expired", "codexErrorInfo": "unauthorized"})
            continue
        if "leak" in text:
            finish_turn(thread_id, turn_id, "failed", {
                "message": "upstream said no: Authorization: Bearer abc.def.ghi; key sk-proj-ABCDEFGHIJKLMNOP; see https://auth.example/cb?code=SECRETCODE&state=xyz&access_token=tok123",
                "codexErrorInfo": "usageLimitExceeded"})
            continue
        if "fail" in text:
            finish_turn(thread_id, turn_id, "failed", {"message": "usage limit reached", "codexErrorInfo": "usageLimitExceeded"})
            continue
        if "checklist" in text:
            # The whole plan each time, as 0.166.0's schema says (TurnPlanUpdatedNotification).
            notify("turn/plan/updated", {"threadId": thread_id, "turnId": turn_id, "explanation": None,
                                         "plan": [{"step": "Read", "status": "pending"},
                                                  {"step": "Write", "status": "pending"}]})
            notify("turn/plan/updated", {"threadId": thread_id, "turnId": turn_id, "explanation": "Reading is done.",
                                         "plan": [{"step": "Read", "status": "completed"},
                                                  {"step": "Write", "status": "inProgress"}]})
        if "phased" in text:
            # A commentary message, then the reply as the final answer.
            stream_message(thread_id, turn_id, "Looking around.", phase="commentary", item_id="item_%s_c" % turn_id)
            stream_message(thread_id, turn_id, reply, phase="final_answer")
        else:
            stream_message(thread_id, turn_id, reply)
        finish_turn(thread_id, turn_id, "completed")
        if "unsent" in text:
            # A turn the runtime starts on its own, with nothing sent for it.
            turn_counter += 1
            own = "turn_%s%d" % (ID_PREFIX, turn_counter)
            notify("turn/started", {"threadId": thread_id, "turn": {"id": own, "status": "inProgress", "items": [], "error": None}})
            finish_turn(thread_id, own, "completed")
    elif method == "review/start":
        # As 0.166.0 answers: like turn/start, then the review as items and a final message.
        thread_id = params["threadId"]
        target = params["target"]
        turn_counter += 1
        turn_id = "turn_%s%d" % (ID_PREFIX, turn_counter)
        turn = {"id": turn_id, "status": "inProgress", "items": [], "error": None}
        send({"id": req_id, "result": {"turn": turn, "reviewThreadId": thread_id}})
        notify("turn/started", {"threadId": thread_id, "turn": turn})
        notify("item/completed", {"threadId": thread_id, "turnId": turn_id, "completedAtMs": 1,
                                  "item": {"id": "item_%s_enter" % turn_id, "type": "enteredReviewMode", "review": "current changes"}})
        stream_message(thread_id, turn_id, "Reviewed %s." % (target.get("instructions") or target["type"]))
        finish_turn(thread_id, turn_id, "completed")
    elif method == "thread/compact/start":
        # Answers {} at once; the compaction runs as a turn of its own.
        thread_id = params["threadId"]
        turn_counter += 1
        turn_id = "turn_%s%d" % (ID_PREFIX, turn_counter)
        send({"id": req_id, "result": {}})
        notify("turn/started", {"threadId": thread_id, "turn": {"id": turn_id, "status": "inProgress", "items": [], "error": None}})
        notify("item/completed", {"threadId": thread_id, "turnId": turn_id, "completedAtMs": 1,
                                  "item": {"id": "item_%s_compact" % turn_id, "type": "contextCompaction"}})
        finish_turn(thread_id, turn_id, "completed")
    elif method == "turn/interrupt" and params.get("turnId") in agents:
        agent = agents.pop(params["turnId"])
        send({"id": req_id, "result": {}})
        notify("turn/completed", {"threadId": agent["thread"],
                                  "turn": {"id": params["turnId"], "rootTurnId": agent["root"], "status": "interrupted",
                                           "items": [], "error": None}})
        activity = agent_activity(agent, "completed")
        notify("item/started", {"threadId": agent["parent"], "turnId": agent["root"], "item": activity, "startedAtMs": 1})
        notify("item/completed", {"threadId": agent["parent"], "turnId": agent["root"], "item": activity, "completedAtMs": 2})
    elif method == "turn/steer":
        # As 0.166.0 answers (the 2026-12-10 recordings): a hanging turn takes the message and echoes it
        # at once with the request's `clientUserMessageId` as `clientId`; otherwise one of the two -32600s.
        thread_id = params["threadId"]
        expected = params.get("expectedTurnId")
        if not (hanging and hanging[0] == thread_id):
            send({"id": req_id, "error": {"code": -32600, "message": "no active turn to steer"}})
        elif compacting:
            # As 0.166.0 answered live (2026-12-11) a steer sent while `/compact` ran.
            send({"id": req_id, "error": {"code": -32600, "message": "cannot steer a compact turn", "data": {
                "codexErrorInfo": {"activeTurnNotSteerable": {"turnKind": "compact"}}}}})
        elif hanging[1] != expected:
            send({"id": req_id, "error": {"code": -32600, "message": "expected active turn id `%s` but found `%s`"
                                          % (expected, hanging[1])}})
        else:
            send({"id": req_id, "result": {"turnId": hanging[1]}})
            steer_counter += 1
            steered = {"type": "userMessage", "id": "user_steer_%d" % steer_counter,
                       "clientId": params.get("clientUserMessageId"),
                       "content": [{"type": "text", "text": params["input"][0]["text"], "text_elements": []}]}
            notify("item/started", {"threadId": thread_id, "turnId": hanging[1], "item": steered, "startedAtMs": 1})
            notify("item/completed", {"threadId": thread_id, "turnId": hanging[1], "item": steered, "completedAtMs": 1})
    elif method == "turn/interrupt":
        if hanging and hanging[1] == params.get("turnId") and any(
                t["itemId"] == "exec-%s" % hanging[1] for t in terminals.get(hanging[0], [])):
            # A stopped command turn reports itself completed before the answer, the order that
            # leaves an adapter nothing to end if it reads the turn's commands only afterwards.
            finish_turn(hanging[0], hanging[1], "interrupted")
            hanging = None
        send({"id": req_id, "result": {}})
        if hanging and hanging[1] == params.get("turnId"):
            if len(hanging) > 2 and hanging[2]:
                notify("item/completed", {"threadId": hanging[0], "turnId": hanging[1], "completedAtMs": 3,
                                          "item": {"id": hanging[2], "type": "agentMessage", "text": ""}})
            finish_turn(hanging[0], hanging[1], "interrupted")
            hanging = None
    elif method in ("thread/backgroundTerminals/list", "thread/backgroundTerminals/terminate") and not experimental:
        send({"id": req_id, "error": {"code": -32600, "message": "%s requires experimentalApi capability" % method}})
    elif method == "thread/backgroundTerminals/list":
        send({"id": req_id, "result": {"data": terminals.get(params["threadId"], []), "nextCursor": None}})
    elif method == "thread/backgroundTerminals/terminate":
        running = terminals.get(params["threadId"], [])
        kept = [t for t in running if t["processId"] != params["processId"]]
        terminals[params["threadId"]] = kept
        send({"id": req_id, "result": {"terminated": len(kept) < len(running)}})
    elif method is None:
        pass  # the answer to a request of the server's own
    elif req_id is not None:
        send({"id": req_id, "error": {"code": -32601, "message": "fake-codex does not implement %s" % method}})
