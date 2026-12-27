"""A local, deterministic Codex protocol fixture. Never executes user input."""
import json
import os
import sys

issue = os.path.basename(os.getcwd())
thread = "demo-" + issue
turn = "turn-" + issue
assert "SYMPHONY_CONSOLE_PASSWORD" not in os.environ


def send(**payload):
    print(json.dumps(payload), flush=True)


def notify(method, **params):
    send(method=method, params=dict(threadId=thread, turnId=turn, **params))


for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    key = request.get("id")
    if method == "initialize":
        send(id=key, result={})
    elif method == "thread/start":
        send(id=key, result={"thread": {"id": thread}})
    elif method == "turn/start":
        send(id=key, result={"turn": {"id": turn}})
        notify("item/agentMessage/delta", itemId="intro",
               delta="This simulated session is ready. Try sending a follow-up or inspecting the test output.")
        notify("item/started", item={"id": "test", "type": "commandExecution", "command": "mix test"})
        notify("item/commandExecution/outputDelta", itemId="test", delta="8 tests, 0 failures\n")
        notify("turn/diff/updated", diff="--- a/example.ex\n+++ b/example.ex\n@@ -1 +1 @@\n-:pending\n+:verified")
        if issue in ("DEMO-2", "DEMO-3"):
            send(id=42, method="item/commandExecution/requestApproval",
                 params=dict(threadId=thread, turnId=turn, command="mix test --cover", cwd=os.getcwd()))
    elif method == "turn/steer":
        send(id=key, result={"turnId": turn})
        notify("item/agentMessage/delta", itemId=key, delta="Follow-up received by " + issue)
    elif method == "turn/interrupt":
        send(id=key, result={})
        notify("turn/completed", turn={"status": "interrupted"})
        break
    elif key == 42:
        notify("item/agentMessage/delta", itemId="decision",
               delta="Simulation received decision: " + request["result"]["decision"])
