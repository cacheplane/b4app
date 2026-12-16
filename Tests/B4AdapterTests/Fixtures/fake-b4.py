#!/usr/bin/env python3
"""Loopback Agent Protocol chat fixture. Standalone is generic unless FAKE_B4_MODE=b4.
The managed CLI selects B4 explicitly. FAKE_B4_STATE preserves server data across restarts,
FAKE_B4_LEDGER records requests and effect counts without headers or bodies, and
FAKE_B4_DROP_ACK=1 loses the first accepted command reply. 'hang' stays active until
exact Run cancellation, 'fail' fails and 'approve' requests two decisions on B4.
"""
import argparse
import hashlib
import json
import os
import sys
import tempfile
import threading
import time
import uuid
from copy import deepcopy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from socketserver import TCPServer
from urllib.parse import parse_qs, unquote, urlsplit

AGENT = os.environ.get("FAKE_B4_ROUTE", "/chat#agent")
TOKEN = os.environ.get("FAKE_B4_TOKEN")
STATE_FILE = os.environ.get("FAKE_B4_STATE")
LEDGER_FILE = os.environ.get("FAKE_B4_LEDGER")
COMMANDS = ("run.start", "input.inject", "input.respond", "state.fork")
CHANGED = threading.Condition()
B4 = False
CORPUS = {}
STATE = {}


class FixtureHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def server_bind(self):
        # HTTPServer's reverse DNS lookup can stall on macOS CI.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


def load_state(mode="generic"):
    global B4, STATE, CORPUS
    if mode not in ("generic", "b4"):
        raise ValueError("Unknown fixture profile")
    B4 = mode == "b4"
    if B4:
        path = Path(__file__).parent / "agent-protocol" / "agent-protocol.fixtures.json"
        rows = json.loads(path.read_text())["b4"]
        CORPUS = {r["name"]: r["value"] for r in rows if r["valid"]}
    if STATE_FILE and os.path.exists(STATE_FILE):
        STATE = json.loads(Path(STATE_FILE).read_text())
        if STATE["mode"] != mode:
            raise ValueError("Fixture profile changed across restart")
    else:
        counts = dict.fromkeys(COMMANDS + ("create", "delete", "cancel"), 0)
        STATE = {"mode": mode, "threads": {}, "runs": {}, "operations": {}, "dropped": False,
                 "ledger": {"requests": [], "effects": counts}}
    save(LEDGER_FILE, STATE["ledger"])


def save(path, value):
    if path:
        # The restart image may contain pending grants. Publish only complete, owner-private files.
        with tempfile.NamedTemporaryFile(mode="w", dir=Path(path).parent, delete=False) as handle:
            json.dump(value, handle)
        os.replace(handle.name, path)


def effect(operation):
    STATE["ledger"]["effects"][operation] += 1


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def identifier():
    return str(uuid.uuid4())


class Refused(Exception):
    def __init__(self, code, status):
        self.code = code
        self.status = status


def require(condition, code="invalid_argument", status=400):
    if not condition:
        raise Refused(code, status)


def canonical(value):
    try:
        require(isinstance(value, str) and str(uuid.UUID(value)) == value)
    except ValueError:
        raise Refused("invalid_argument", 400)
    return value


def unsigned(value):
    return type(value) is int and 0 <= value <= 9007199254740991


def agent():
    flags = {"ap.io.messages": True, "ap.io.streaming": True}
    if not B4:
        return {"agent_id": AGENT, "name": "Chat", "capabilities": flags}
    row = deepcopy(CORPUS["supported injection advertises schema and limits"])
    row["agent_id"] = AGENT
    capabilities = row["capabilities"]
    capabilities.update(flags)
    capabilities["run.b4.controls"]["fork"] = True
    for name in ("protocol", "recovery", "permissions"):
        capabilities["run.b4." + name] = deepcopy(CORPUS["capability " + name])
    protocol = capabilities["run.b4.protocol"]
    protocol["transports"]["websocket"] = False
    protocol["webhooks"] = False
    capabilities["run.b4.permissions"].update(allowAlways=False, responseSchema={"type": "object"})
    metadata = row["metadata"]["b4"]
    metadata["schemas"]["recovery"] = {"type": "object"}
    metadata["limits"]["viewer"] = {"events": 256, "bytes": 1048576}
    return row


def schemas():
    messages = {"type": "object", "properties": {"messages": {"type": "array", "items": {"type": "object"}}}}
    return {"agent_id": AGENT, "input_schema": messages, "output_schema": messages, "state_schema": messages}


def new_thread(tid, metadata):
    stamp = now()
    row = {"thread_id": tid, "created_at": stamp, "updated_at": stamp, "status": "idle",
           "metadata": metadata, "messages": [], "values": {}}
    thread = {"row": row, "current": None, "generation": identifier(), "events": [],
              "pending": [], "activity": [], "history": []}
    STATE["threads"][tid] = thread
    return thread


def create(body):
    require(set(body) <= {"thread_id", "metadata", "if_exists"})
    tid = canonical(body["thread_id"]) if "thread_id" in body else identifier()
    metadata = body.get("metadata", {})
    require(isinstance(metadata, dict) and not any(k == "b4" or k.startswith("b4.") for k in metadata))
    require(body.get("if_exists", "raise") in ("raise", "do_nothing"))
    if tid in STATE["threads"]:
        require(body.get("if_exists") == "do_nothing", "thread_exists", 409)
        return snapshot(STATE["threads"][tid])
    thread = new_thread(tid, metadata)
    effect("create")
    return snapshot(thread)


def history_cursor(thread, checkpoint):
    if not B4:
        return checkpoint
    return "b4h1.%d.%s" % (len(thread["events"]), checkpoint)


def coverage(thread, before=None):
    return {"anchor": thread["generation"], "nextBefore": before, "complete": before is None}


def snapshot(thread):
    row = deepcopy(thread["row"])
    if not B4:
        return row
    events, history = thread["events"], thread["history"]
    seq = len(events)
    recovery = {"v": 1, "generation": thread["generation"], "throughSeq": seq,
                "eventId": events[-1]["eventId"] if seq else None, "revision": str(seq),
                "history": coverage(thread), "turn": None, "run": None, "maintenance": None,
                "pending": thread["pending"], "activity": thread["activity"],
                "retention": dict(CORPUS["recovery"]["retention"], oldestSeq=min(seq, 1), latestSeq=seq)}
    if history:
        checkpoint = history[-1]["checkpoint"]["checkpoint_id"]
        recovery["checkpoint"] = {"checkpoint_id": checkpoint, "namespace": []}
        if len(history) > 1:
            recovery["history"] = coverage(thread, history_cursor(thread, checkpoint))
    if thread["current"]:
        run = STATE["runs"][thread["current"]]
        b4 = run["metadata"]["b4"]
        summary = {k: b4[k] for k in ("turnId", "phase", "continuation", "effectsUncertain",
                                      "previousRunId", "reason") if k in b4}
        summary.update(runId=run["run_id"], agentId=AGENT, status=run["status"])
        recovery["run"] = summary
        recovery["turn"] = {"turnId": b4["turnId"], "currentRunId": run["run_id"],
                            "state": thread["turnState"], "continuation": b4["continuation"]}
    row["metadata"]["b4"] = recovery
    return row


def history_page(thread, query):
    require(set(query) <= {"before", "limit"} and all(len(v) == 1 for v in query.values()))
    limit = query.get("limit", ["10"])[0]
    require(limit.isdigit() and len(limit) <= 4 and 1 <= int(limit) <= 1000)
    rows = thread["history"]
    if "before" in query:
        before = query["before"][0]
        index = next((i for i, r in enumerate(rows)
                      if history_cursor(thread, r["checkpoint"]["checkpoint_id"]) == before), None)
        require(index is not None, "history_changed", 409)
        rows = rows[:index]
    page = deepcopy(rows[-int(limit):][::-1])
    if B4:
        for i, row in enumerate(page, 1):
            metadata = row["metadata"]["b4"]
            metadata["revision"] = str(len(thread["events"]))
            more = history_cursor(thread, row["checkpoint"]["checkpoint_id"]) if i < len(rows) else None
            metadata["history"] = coverage(thread, more)
    return page


def emit(thread, method, data):
    events = thread["events"]
    params = {"namespace": [], "timestamp": int(time.time() * 1000), "data": data}
    event = {"type": "event", "method": method, "params": params}
    if B4:
        run = STATE["runs"][thread["current"]]
        seq = len(events) + 1
        event.update(seq=seq, eventId="b4e1.%s.%s" % (thread["generation"], seq),
                     b4={"v": 1, "generation": thread["generation"], "runId": run["run_id"],
                         "turnId": run["metadata"]["b4"]["turnId"]})
    events.append(event)


def message(thread, run, item):
    thread["row"]["messages"].append(item)
    run["messages"].append(item)
    if B4:
        thread["activity"].append({"id": item["id"], "namespace": [], "runId": run["run_id"],
                                   "turnId": run["metadata"]["b4"]["turnId"], "type": "message",
                                   "payload": {"id": item["id"]}, "state": "completed",
                                   "sourceSeq": len(thread["events"]), "effectsUncertain": False})


def reply(thread, run, partial=False):
    blocks = [{"type": "text", "text": word} for word in ("Hello ", "from fake B4.")]
    item = {"id": identifier(), "role": "assistant", "content": blocks}
    emit(thread, "messages", {"event": "message-start", "role": "ai", "id": item["id"]})
    for index, block in enumerate(blocks):
        emit(thread, "messages", {"event": "content-block-start", "index": index,
                                  "content": {"type": "text", "text": ""}})
        emit(thread, "messages", {"event": "content-block-delta", "index": index,
                                  "delta": {"type": "text-delta", "text": block["text"]}})
        if partial:
            return
        emit(thread, "messages", {"event": "content-block-finish", "index": index, "content": block})
    emit(thread, "messages", {"event": "message-finish"})
    message(thread, run, item)


def park(thread, run):
    pause = identifier()
    for i in range(2):
        prompt = deepcopy(CORPUS["pending"])
        prompt.update(runId=run["run_id"], turnId=run["metadata"]["b4"]["turnId"])
        data = prompt["data"]
        data["interruptId"] = identifier()
        data["payload"]["request"].update(detail="echo %d" % i, toolCallId=identifier())
        data["b4"].update(pausedGeneration=pause, proposalHash=identifier(), grant="private-" + identifier())
        thread["pending"].append(prompt)
        STATE["ledger"]["effects"]["tool." + data["interruptId"]] = 0
        # Authority is available only in an authorized Thread read.
        emit(thread, "input.requested", {"interruptId": data["interruptId"], "payload": data["payload"]})


def settle(thread, run, reason):
    status, state, event, availability = {
        "completed": ("success", "completed", "completed", "idle"),
        "permission": ("interrupted", "waiting", "interrupted", "interrupted"),
        "execution_error": ("error", "error", "failed", "error"),
        "user_stop": ("interrupted", "stopped", "interrupted", "idle"),
    }[reason]
    run.update(status=status, updated_at=now())
    thread["row"].update(status=availability, updated_at=run["updated_at"])
    thread["turnState"] = state
    emit(thread, "lifecycle", {"event": event})
    checkpoint = identifier()
    row = {"checkpoint": {"checkpoint_id": checkpoint}, "values": {}, "messages": list(run["messages"])}
    if B4:
        run["metadata"]["b4"].update(phase="settled", reason=reason, settledAt=run["updated_at"],
                                     continuation="waiting" if state == "waiting" else "closed")
        lineage = {"checkpointId": checkpoint, "namespace": [], "fragmentIndex": 0, "originRunId": run["run_id"]}
        row["metadata"] = {"b4": {"v": 1, "generation": thread["generation"], "namespace": [],
                                  "lineage": lineage, "throughSeq": len(thread["events"]),
                                  "activity": [a for a in thread["activity"] if a["runId"] == run["run_id"]]}}
    thread["history"].append(row)


def tool_outcomes(thread, run, decisions):
    for prompt in thread["pending"]:
        data = prompt["data"]
        key = data["interruptId"]
        call_id = data["payload"]["request"]["toolCallId"]
        if decisions[key] == "once":
            effect("tool." + key)
            emit(thread, "tools", {"event": "tool-started", "toolCallId": call_id, "toolName": "echo"})
            outcome = {"event": "tool-finished", "toolCallId": call_id, "output": "ok"}
            state = "completed"
        else:
            outcome = {"event": "tool-error", "toolCallId": call_id, "message": "Permission denied"}
            state = "denied"
        emit(thread, "tools", outcome)
        thread["activity"].append({"id": call_id, "namespace": [], "runId": run["run_id"],
                                   "turnId": run["metadata"]["b4"]["turnId"], "type": "tool",
                                   "payload": outcome, "state": state,
                                   "sourceSeq": len(thread["events"]), "effectsUncertain": False})


def start(thread, submission, user=None, previous=None, decisions=None):
    stamp, rid = now(), identifier()
    run = {"run_id": rid, "agent_id": AGENT, "thread_id": thread["row"]["thread_id"], "created_at": stamp,
           "updated_at": stamp, "status": "pending", "metadata": {}, "messages": []}
    if B4:
        meta = {"v": 1, "generation": thread["generation"], "turnId": rid, "phase": "running",
                "continuation": "none", "effectsUncertain": False, "acceptedAt": stamp,
                "submissionKind": "b4", "submissionId": submission}
        if previous:
            meta.update(previousRunId=previous["run_id"], turnId=previous["metadata"]["b4"]["turnId"])
        run["metadata"]["b4"] = meta
    STATE["runs"][rid] = run
    thread.update(current=rid, turnState="running")
    thread["row"].update(status="busy", updated_at=stamp)
    emit(thread, "lifecycle", {"event": "started"})
    if B4:
        emit(thread, "lifecycle", {"event": "running"})
    if decisions:
        tool_outcomes(thread, run, decisions)
    thread["pending"] = []
    text = ""
    if user:
        message(thread, run, user)
        text = user["content"]
    if text == "hang":
        reply(thread, run, partial=True)
        return run
    if text == "approve" and B4:
        park(thread, run)
        settle(thread, run, "permission")
    elif text == "fail":
        settle(thread, run, "execution_error")
    else:
        reply(thread, run)
        settle(thread, run, "completed")
    return run


def validate_answers(thread, entries):
    pending = {p["data"]["interruptId"]: p for p in thread["pending"]}
    require(isinstance(entries, list) and pending and len(entries) == len(pending), "incomplete_responses")
    for entry in entries:
        require(isinstance(entry, dict) and set(entry) == {"namespace", "interruptId", "response"})
        require(isinstance(entry["interruptId"], str))
        prompt = pending.pop(entry["interruptId"], None)
        require(prompt and entry["namespace"] == prompt["namespace"], "incomplete_responses")
        answer = entry["response"]
        require(isinstance(answer, dict) and set(answer) == {"decision", "grant"}, "grant_invalid")
        require(answer["grant"] == prompt["data"]["b4"]["grant"], "grant_invalid")
        require(answer["decision"] in ("once", "deny"))


def execute(thread, command):
    method = command.get("method")
    require(method in COMMANDS and (B4 or method == "run.start"))
    keys = {"id", "method", "params"}
    if method == "state.fork":
        keys.add("b4")
    require(set(command) == keys and isinstance(command["params"], dict))
    params = command["params"]
    tid = thread["row"]["thread_id"]
    previous = STATE["runs"].get(thread["current"])
    submission = target = input_id = None
    if B4:
        if method == "state.fork":
            carrier = command["b4"]
        elif method == "input.inject":
            require(isinstance(params.get("message"), dict))
            carrier = params["message"].get("b4")
        else:
            metadata = params.get("metadata")
            require(isinstance(metadata, dict) and set(metadata) == {"b4"})
            carrier = metadata["b4"]
        require(isinstance(carrier, dict) and set(carrier) == {"v", "submissionId", "expected"})
        require(type(carrier["v"]) is int and carrier["v"] == 1)
        submission = canonical(carrier["submissionId"])
        # Correlation IDs may differ across an exact retry. Never store the answer grants here.
        encoded = json.dumps([tid, method, params, command.get("b4")], sort_keys=True).encode()
        fingerprint = hashlib.sha256(encoded).hexdigest()
        stored = STATE["operations"].get(submission)
        if stored:
            require(stored["fingerprint"] == fingerprint, "submission_conflict")
            require(stored["receipt"]["runId"] in STATE["runs"], "submission_target_gone")
            return success(command, stored["thread"], dict(stored["receipt"], replayed=True))
        expected = {"generation": thread["generation"]}
        if method.startswith("input."):
            target = thread["current"]
            require(target is not None, "stale_generation")
            expected["runId"] = target
        if method == "input.respond":
            require(thread["pending"], "stale_generation")
            expected["pausedGeneration"] = thread["pending"][0]["data"]["b4"]["pausedGeneration"]
        require(carrier["expected"] == expected, "stale_generation")

    if method == "run.start":
        require(set(params) == ({"assistantId", "input", "metadata"} if B4 else {"assistantId", "input"}))
        require(params["assistantId"] == AGENT)
        payload = params["input"]
        require(isinstance(payload, dict) and set(payload) == {"messages"})
        require(isinstance(payload["messages"], list) and len(payload["messages"]) == 1)
        user = payload["messages"][0]
        require(isinstance(user, dict) and set(user) == {"id", "role", "content"} and user["role"] == "user")
        require(isinstance(user["content"], str) and user["content"] and isinstance(user["id"], str) and user["id"])
        require(thread["row"]["status"] not in ("busy", "interrupted"), "thread_busy")
        require(all(item["id"] != user["id"] for item in thread["row"]["messages"]))
        run = start(thread, submission, user=user)
    elif method == "input.inject":
        require(set(params) == {"namespace", "message"} and params["namespace"] == [])
        item = params["message"]
        require(set(item) == {"role", "content", "b4"} and item["role"] == "user")
        require(isinstance(item["content"], str) and item["content"] and previous["status"] == "pending")
        run, input_id = previous, identifier()
        disposition = {"v": 1, "inputId": input_id, "runId": target, "turnId": run["metadata"]["b4"]["turnId"],
                       "disposition": "applied"}
        emit(thread, "custom", {"name": "b4.input", "payload": disposition})
        message(thread, run, {"id": input_id, "role": "user", "content": item["content"]})
    elif method == "input.respond":
        require(set(params) == {"metadata", "responses"}, "incomplete_responses")
        validate_answers(thread, params["responses"])
        # Only after the complete answer set validates can any simulated tool take effect.
        decisions = {entry["interruptId"]: entry["response"]["decision"] for entry in params["responses"]}
        run = start(thread, submission, previous=previous, decisions=decisions)
    else:
        require(set(params) == {"checkpointId"})
        checkpoint = canonical(params["checkpointId"])
        source = next((i for i, r in enumerate(thread["history"])
                       if r["checkpoint"]["checkpoint_id"] == checkpoint), None)
        require(source is not None, "not_found")
        destination = new_thread(identifier(), {})
        destination["row"]["messages"] = [item for row in thread["history"][:source+1] for item in row["messages"]]
        run = start(destination, submission)

    effect(method)
    if not B4:
        return {"type": "success", "id": command["id"], "result": {"runId": run["run_id"]}}
    receipt = {"submissionKind": "b4", "submissionId": submission, "runId": run["run_id"],
               "turnId": run["metadata"]["b4"]["turnId"], "acceptedAt": now(), "replayed": False,
               "disposition": "accepted"}
    if input_id:
        receipt.update(inputId=input_id, disposition="applied")
    STATE["operations"][submission] = {"source": tid, "target": target, "thread": run["thread_id"],
                                       "fingerprint": fingerprint, "receipt": receipt}
    return success(command, run["thread_id"], receipt)


def success(command, tid, receipt):
    result = {"runId": receipt["runId"]}
    frame = {"type": "success", "id": command["id"], "result": result}
    metadata = {"v": 1, "receipt": receipt}
    if command["method"].startswith("input."):
        result["b4"] = metadata
    else:
        frame["meta"] = {"b4": metadata}
        if command["method"] == "state.fork":
            result["threadId"] = tid
    return frame


def submit(thread, body):
    require(unsigned(body.get("id")))
    try:
        return execute(thread, body)
    except Refused as refusal:
        frame = {"type": "error", "id": body["id"], "error": "invalid_argument", "message": "Command refused"}
        if B4:
            frame["meta"] = {"b4": {"v": 1, "code": refusal.code}}
        return frame


def lookup(metadata):
    require(B4 and metadata.get("b4.submissionKind") == "b4")
    require(set(metadata) <= {"b4.submissionKind", "b4.submissionId", "b4.operationThreadId", "b4.targetRunId"})
    submission = canonical(metadata.get("b4.submissionId"))
    source = canonical(metadata.get("b4.operationThreadId"))
    target = canonical(metadata["b4.targetRunId"]) if "b4.targetRunId" in metadata else None
    saved = STATE["operations"].get(submission)
    if not saved or saved["source"] != source or saved["target"] != target:
        return []
    run = deepcopy(STATE["runs"].get(saved["receipt"]["runId"]))
    require(run is not None, "submission_target_gone", 409)
    run["metadata"]["b4"]["lookup"] = {"submissionId": submission, "submissionKind": "b4",
                                       "state": "accepted", "receipt": saved["receipt"]}
    return [run]


def search(resource, body):
    fields = {"agents": {"name"}, "threads": {"status", "values"}, "runs": {"status", "thread_id", "agent_id"}}
    require(set(body) <= fields[resource] | {"limit", "offset", "metadata"})
    limit, offset = body.get("limit", 10), body.get("offset", 0)
    require(unsigned(limit) and 1 <= limit <= 1000 and unsigned(offset))
    metadata = body.get("metadata", {})
    require(isinstance(metadata, dict) and "b4" not in metadata)
    if any(k.startswith("b4.") for k in metadata):
        require(resource == "runs")
        rows = lookup(metadata)
        metadata = {}
    elif resource == "agents":
        rows = [agent()]
    elif resource == "runs":
        rows = list(STATE["runs"].values())
    else:
        # Collections never contain pending grants.
        rows = [thread["row"] for thread in STATE["threads"].values()]
    rows = [row for row in rows if all(body[k] == row.get(k) for k in fields[resource] & set(body))
            and all(row.get("metadata", {}).get(k) == v for k, v in metadata.items())]
    return rows[offset:offset+limit]


def cancel(run, query):
    require(set(query) <= {"wait", "action"} and query.get("wait", ["false"]) in (["false"], ["true"])
            and query.get("action", ["interrupt"]) == ["interrupt"])
    thread = STATE["threads"][run["thread_id"]]
    require(thread["current"] == run["run_id"], "stale_generation", 409)
    if thread["pending"]:
        thread.update(pending=[], turnState="stopped")
        thread["row"].update(status="idle", updated_at=now())
        run["metadata"]["b4"]["continuation"] = "closed"
        emit(thread, "lifecycle", {"event": "interrupted"})
    else:
        require(run["status"] == "pending", "invalid_argument", 409)
        # The final model step may complete before cooperative Stop takes effect.
        settle(thread, run, "completed" if os.environ.get("FAKE_B4_FINISH_ON_CANCEL") == "1" else "user_stop")
    effect("cancel")


class Subscription:
    def __init__(self, thread, body):
        require(set(body) <= {"channels", "namespaces", "depth", "since", "b4"})
        channels = body.get("channels")
        require(isinstance(channels, list) and channels and all(isinstance(c, str) for c in channels))
        known = {"lifecycle", "messages", "input", "values", "updates", "tools", "tasks", "checkpoints", "custom"}
        require(all(c in known or (c.startswith("custom:") and len(c) > 7 and "\r" not in c and "\n" not in c)
                    for c in channels))
        namespaces = body.get("namespaces", [[]])
        require(isinstance(namespaces, list) and all(isinstance(ns, list) and
                all(isinstance(v, str) for v in ns) for ns in namespaces))
        require(unsigned(body.get("depth", 0)))
        if B4 and ("since" in body or "b4" in body):
            require(body.get("b4") == {"v": 1, "generation": thread["generation"]}, "resync_required", 409)
        else:
            require("b4" not in body)
        self.thread = thread
        self.channels = channels if [] in namespaces else []
        self.cursor = body.get("since", len(thread["events"]))
        require(unsigned(self.cursor) and self.cursor <= len(thread["events"]), "resync_required", 409)
        # b4run hydrates a root `values` subscription with one derived snapshot of the state through
        # the cursor: no `seq` and no `eventId`, so it never advances the cursor (subscriptions.ts).
        self.snapshot = B4 and "values" in self.channels

    def frames(self):
        tid = self.thread["row"]["thread_id"]
        if self.snapshot:
            with CHANGED:
                baseline = {"type": "event", "method": "values",
                            "params": {"namespace": [], "timestamp": int(time.time() * 1000),
                                       "data": self.thread["row"].get("values", {})},
                            "b4": {"v": 1, "generation": self.thread["generation"],
                                   "delivery": "snapshot", "throughSeq": self.cursor}}
            yield ("event: message\ndata: " + json.dumps(baseline) + "\n\n").encode()
        while True:
            with CHANGED:
                if STATE["threads"].get(tid) is not self.thread:
                    return
                events = self.thread["events"]
                if self.cursor == len(events):
                    CHANGED.wait(timeout=1)
                batch = events[self.cursor:]
                self.cursor += len(batch)
            if not batch:
                yield b": ping\n\n"
            for event in batch:
                channel = event["method"].split(".")[0]
                if channel not in self.channels and not (
                    channel == "custom" and "custom:" + event["params"]["data"]["name"] in self.channels
                ):
                    continue
                # b4run names every frame `event: message` (sse.ts).
                prefix = "id: %s\nevent: message\n" % event["eventId"] if B4 else ""
                yield (prefix + "data: " + json.dumps(event) + "\n\n").encode()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print("fake-b4: %s %s" % (self.command, self.path), file=sys.stderr, flush=True)

    def readiness(self):
        ready = {"status": "ready", "checks": {"threads": {"status": "ready"}}}
        if os.environ.get("FAKE_B4_READINESS_TRANSITIONS") == "1":
            attempt = getattr(self.server, "readiness_attempts", 0) + 1
            self.server.readiness_attempts = attempt
            if attempt == 1:
                return 503, CORPUS["readiness"]
            if attempt == 2:
                return 503, ready
            if attempt == 3:
                return 200, {"status": "not_ready", "checks": {}}
            if attempt == 4:
                ready["checks"]["threads"]["status"] = "not_ready"
        return 200, ready

    def route(self, url, body):
        method = self.command
        path = url.path
        if B4 and method == "GET":
            if path == "/healthz":
                return 200, CORPUS["health"]
            if path == "/readyz":
                return self.readiness()
        if TOKEN:
            require(self.headers.get("Authorization") == "Bearer " + TOKEN, "auth_required", 401)
        parts = [unquote(p) for p in path[1:].split("/")]
        group = parts[0]
        query = parse_qs(url.query, keep_blank_values=True)
        if parts == ["threads"] and method == "POST":
            require(not query)
            return 200, create(body)
        if group in ("agents", "threads", "runs") and parts[1:] == ["search"] and method == "POST":
            require(not query)
            return 200, search(group, body)
        require(len(parts) in (2, 3), "not_found", 404)
        key, tail = parts[1], parts[2:]
        if group == "agents" and method == "GET" and key == AGENT and tail in ([], ["schemas"]):
            require(not query)
            return 200, schemas() if tail else agent()
        if group == "runs" and key in STATE["runs"]:
            run = STATE["runs"][key]
            if not tail and method == "GET":
                require(not query)
                return 200, run
            if tail == ["cancel"] and method == "POST":
                require(not body)
                cancel(run, query)
                return 204, None
        require(group == "threads" and key in STATE["threads"], "not_found", 404)
        thread = STATE["threads"][key]
        if tail == ["history"] and method == "GET":
            return 200, history_page(thread, query)
        if not tail:
            require(not query)
            if method == "GET":
                return 200, snapshot(thread)
            require(method == "DELETE", "not_supported", 405)
            require(os.environ.get("FAKE_B4_NO_DELETE") != "1", "not_supported", 405)
            require(os.environ.get("FAKE_B4_DELETE_404") != "1", "not_found", 404)
            if os.environ.get("FAKE_B4_DEFER_DELETE") == "1":
                return 202, None
            del STATE["threads"][key]
            STATE["runs"] = {k: v for k, v in STATE["runs"].items() if v["thread_id"] != key}
            effect("delete")
            return 204, None
        if method == "POST" and tail == ["stream"]:
            require(not query and "text/event-stream" in self.headers.get("Accept", ""))
            return 200, Subscription(thread, body)
        if method == "POST" and tail == ["commands"]:
            require(not query)
            return 200, submit(thread, body)
        raise Refused("not_found", 404)

    def handle_request(self):
        url = urlsplit(self.path)
        entry = {"method": self.command, "path": url.path, "query": url.query}
        try:
            length = int(self.headers.get("Content-Length", 0))
            if not 0 <= length <= 1048576:
                raise ValueError("Invalid body length")
            raw = self.rfile.read(length)
            body = json.loads(raw) if raw else {}
        except ValueError:
            body = None
        if url.path.endswith("/commands") and isinstance(body, dict) and body.get("method") in COMMANDS:
            entry["command"] = body["method"]
        self.close_connection = True
        with CHANGED:
            if LEDGER_FILE:
                STATE["ledger"]["requests"].append(entry)
            try:
                require(isinstance(body, dict))
                status, result = self.route(url, body)
            except Refused as refusal:
                status = refusal.status
                result = {"message": "Request refused", "code": refusal.code}
            accepted = isinstance(result, dict) and result.get("type") == "success"
            drop = accepted and os.environ.get("FAKE_B4_DROP_ACK") == "1" and not STATE["dropped"]
            if drop:
                STATE["dropped"] = True
            if self.command != "GET" or LEDGER_FILE:
                save(STATE_FILE, STATE)
            save(LEDGER_FILE, STATE["ledger"])
            if accepted or status == 204:
                CHANGED.notify_all()
            stream = isinstance(result, Subscription)
            data = b"" if stream or result is None else json.dumps(result).encode()
        try:
            self.send_response(status)
            self.send_header("Content-Type", "text/event-stream" if stream else "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            if not stream:
                self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            if drop:
                # A truncated response avoids a transparent transport retry on an unopened reply.
                self.wfile.write(data[:1])
                return
            if stream:
                self.wfile.write(b": subscribed\n\n")
                self.wfile.flush()
                for frame in result.frames():
                    self.wfile.write(frame)
                    self.wfile.flush()
            else:
                self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    do_GET = do_POST = do_DELETE = do_PATCH = do_PUT = handle_request


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--host", choices=["127.0.0.1"], default="127.0.0.1")
    options = parser.parse_args()
    load_state(os.environ.get("FAKE_B4_MODE", "generic"))
    with FixtureHTTPServer((options.host, options.port), Handler) as server:
        port = server.server_address[1]
        port_file = os.environ.get("FAKE_B4_PORT_FILE")
        if port_file:
            Path(port_file).write_text(str(port))
        print("fake-b4 listening on http://127.0.0.1:%d" % port, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
