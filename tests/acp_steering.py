"""ACP test peer. It requires genuine mid-turn requests and interleaves frames."""
import json
import sys
import time


def request(method):
    frame = json.loads(input())
    assert frame["method"] == method
    return frame


def send(**fields):
    print(json.dumps(dict(jsonrpc="2.0", **fields)), flush=True)


def update(text):
    return dict(jsonrpc="2.0", method="session/update", params=dict(
        sessionId="live", update=dict(sessionUpdate="agent_message_chunk",
                                     content=dict(type="text", text=text))))


init = request("initialize")
send(id=init["id"], result={"protocolVersion": 1, "_meta": {"steering": {"supported": True}}})
create = request("session/new")
send(id=create["id"], result={"sessionId": "live"})
turn = request("session/prompt")
prompt = turn["params"]["prompt"][0]["text"]
if prompt.endswith("reconstruct"):
    assert "注入的指令" in prompt
    assert all(value not in prompt for value in ("延后请求", "未确认", "拒绝追加"))
    print(json.dumps(update("history verified")), flush=True)
    send(id=turn["id"], result={"stopReason": "end_turn"})
    sys.exit(0)

if prompt == "approval":
    send(id="permission", method="session/request_permission", params={
        "sessionId": "live", "toolCall": {"title": "Inspect", "toolCallId": "1"},
        "options": [{"kind": "allow_once", "optionId": "yes"},
                    {"kind": "reject_once", "optionId": "no"}]})
    answer = json.loads(input())
    assert answer["id"] == "permission"
    assert answer["result"]["outcome"]["optionId"] == "no"
frame = json.dumps(update("ready+"))
# Hold an incomplete response line while the client writes a steering request.
sys.stdout.write(frame[:41])
sys.stdout.flush()
seen = set()
while True:
    try:
        msg = request("_session/steering")
    except EOFError:
        sys.exit(0)
    assert msg["id"] not in seen
    seen.add(msg["id"])
    params = msg["params"]
    assert params["sessionId"] == "live"
    assert params["_meta"]["steering"]["idleBehavior"] == "promptRequired"
    instruction, = params["prompt"]
    assert instruction["type"] == "text"
    text = instruction["text"]
    if len(seen) == 1:
        print(frame[41:], flush=True)
    if prompt == "no-receipt":
        # Stay alive while the server is interrupted. Exit on closed stdin.
        sys.stdin.read()
        sys.exit(0)
    if text == "延后请求":
        send(id=msg["id"], result={"outcome": "promptRequired"})
    elif text == "拒绝追加":
        send(id=msg["id"], error={"code": -32601, "message": "not supported"})
    elif text == "未确认":
        send(id=msg["id"], result={"outcome": "unrecognized"})
    else:
        if prompt == "series" and len(seen) == 1:
            time.sleep(0.18)
        send(id=msg["id"], result={"outcome": "injected"})
        print(json.dumps(update("accepted")), flush=True)
    if prompt != "series" or len(seen) == 5:
        send(id=turn["id"], result={"stopReason": "end_turn"})
        break
