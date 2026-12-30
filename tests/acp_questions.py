"""ACP v1 test peer requiring actual typed responses from Aster's runtime."""
import json


def send(**frame):
    print(json.dumps(dict(jsonrpc="2.0", **frame)), flush=True)


def read(method):
    frame = json.loads(input())
    assert frame["method"] == method
    return frame


def ask(identifier, **changes):
    params = dict(sessionId="live", mode="form", message="这次交付需要哪些内容？", requestedSchema=schema)
    params.update(changes)
    send(method="elicitation/create", id=identifier, params=params)
    reply = json.loads(input())
    assert reply["id"] == identifier
    return reply["result"]


init = read("initialize")
assert init["params"]["clientCapabilities"]["elicitation"] == {"form": {}}
send(id=init["id"], result=dict(protocolVersion=1, _meta=dict(steering=dict(supported=True))))
send(id=read("session/new")["id"], result=dict(sessionId="live"))
turn = read("session/prompt")
prompt = turn["params"]["prompt"][0]["text"]
schema = dict(type="object", required=["scope"], properties=dict(
    scope=dict(type="string", title="改动范围", description="选择一种处理方式", oneOf=[
        dict(const="docs", title="只更新文档"), dict(const="both", title="文档和代码")]),
    title=dict(type="string", title="补充说明", maxLength=80)))
def update(event_type, **values):
    send(method="session/update", params=dict(sessionId="live", update=dict(sessionUpdate=event_type, **values)))


def plan(done=False):
    entries = [dict(content=label, status="completed" if done else status, priority=priority)
               for label, status, priority in [
                   ("检查现有项目结构", "completed", "high"),
                   ("确认本次改动范围", "in_progress", "high"),
                   ("更新示例与文档", "pending", "medium"),
                   ("运行回归测试", "pending", "medium")]]
    update("plan", entries=entries, _meta=dict(note="internal-marker"))


if prompt in ("progress", "mobile") or prompt.startswith("整理工作区的"):
    update("plan", entries=[dict(content="检查工作区", status="pending")])
    plan()
    for index, category in enumerate(("search", "read", "execute")):
        tool = dict(toolCallId=f"internal-marker-{index}")
        update("tool_call", **tool, kind=category, title="internal-marker", status="pending",
               rawInput=dict(cmd="internal-marker"))
        update("tool_call_update", **tool, status="in_progress", content=["internal-marker"])
        if index < 2:
            update("tool_call_update", **tool, status="completed", rawOutput="internal-marker")
            update("tool_call", **tool, kind="edit", title="internal-marker", status="pending")
    result = ask("selection")
    if prompt == "mobile":
        assert result == dict(action="accept", content=dict(scope="both", title="notes"))
    else:
        assert result["action"] == "accept" and result["content"]["scope"] == "both"
    update("tool_call_update", **tool, status="completed")
    plan(True)
elif prompt == "typed":
    schema["properties"].update(
        merge=dict(type="boolean", default=False),
        quantity=dict(type="integer", minimum=1, maximum=9, default=3),
        scale=dict(type="number", minimum=-1.25, maximum=1.25),
        tags=dict(type="array", items=dict(type="string", enum=["X", "Y", "Z"]), minItems=1, maxItems=2),
        ignored=dict(type="string"))
    schema["required"] += ["title", "tags", "merge", "quantity", "scale"]
    for idx, change in enumerate([
            dict(sessionId="wrong"), dict(requestId="x"),
            dict(mode="url", url="https://invalid.invalid/"),
            dict(message="Enter a password"), dict(message="请输入验证码"),
            dict(requestedSchema=dict(type="object", properties=dict(API_KEY=dict(type="string")))),
            dict(requestedSchema=dict(type="object", properties=dict(code=dict(type="string", pattern="[0-9]+")))),
            dict(requestedSchema=dict(type="object", properties=dict(nested=dict(type="object")))),
            dict(requestedSchema=dict(type="object", properties=dict(k=dict(type="string")), required=["no"])),
    ]):
        assert ask(idx, **change) == {"action": "decline"}
    result = ask("first")
    assert result == dict(action="accept", content=dict(scope="both", title="transient-user-input",
                  merge=False, quantity=7, scale=-0.25, tags=["Y", "Z"]))
    assert type(result["content"]["quantity"]) is int
    assert type(result["content"]["merge"]) is bool
    assert ask("first") == {"action": "decline"}
elif prompt.startswith("检查文档和最近"):
    assert ask("selection") == dict(action="accept", content=dict(scope="both", title="keep summary"))
elif prompt in ("decline", "cancel"):
    assert ask("dismiss") == {"action": prompt}
else:
    result = ask("selection")
    assert result["action"] == "accept" and result["content"]["scope"] == "both"
send(method="session/update", params=dict(sessionId="live", update=dict(
    sessionUpdate="agent_message_chunk", content=dict(type="text", text="answer verified"))))
send(id=turn["id"], result={"stopReason": "end_turn"})
