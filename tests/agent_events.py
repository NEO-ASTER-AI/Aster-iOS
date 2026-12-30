"""Protocol test peers, no network and no provider credentials."""
import json
import base64
import os
import sys

def emit(message):
    print(json.dumps(message), flush=True)

kind=sys.argv[1]
assert "ASTER_TOKEN" not in os.environ
if kind=="acp":
    def respond(request,result):
        emit(dict(jsonrpc="2.0",id=request["id"],result=result))
    respond(json.loads(input()),{"protocolVersion":1,"agentCapabilities":{"loadSession":True,"promptCapabilities":{"image":True}}})
    start=json.loads(input())
    if start["method"]=="session/load":
        assert start["params"]["sessionId"]=="native"
        emit(dict(jsonrpc="2.0",method="session/update",params={
            "sessionId":"native","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"replayed"}}}))
        respond(start,{})
        expected="second"
    else:
        assert start["method"]=="session/new"
        respond(start,{"sessionId":"native"})
        expected="first"
    request=json.loads(input())
    blocks=request["params"]["prompt"]
    if len(blocks)==2:
        image=blocks[1]
        assert image["type"]=="image" and image["mimeType"]=="image/png"
        assert base64.b64decode(image["data"]).startswith(b"\x89PNG")
    assert blocks[0]["text"]==expected
    emit(dict(jsonrpc="2.0",method="session/update",params={
        "sessionId":"native","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":expected}}}))
    respond(request,{"stopReason":"end_turn","usage":{"inputTokens":3,"outputTokens":2}})
else:
    prompt=sys.stdin.read()
    if "--image" in sys.argv:
        assert kind=="codex"
        path=sys.argv[sys.argv.index("--image")+1]
        with open(path,"rb") as file:
            assert file.read(4)==b"\x89PNG"
        with open(os.path.join(os.path.dirname(__file__),"image-path.txt"),"w") as out:
            out.write(path)
    if "--input-format" in sys.argv:
        assert kind=="claude"
        frame=json.loads(prompt)
        assert frame["type"]=="user"
        block,image=frame["message"]["content"]
        assert image["type"]=="image" and image["source"]["media_type"]=="image/png"
        assert base64.b64decode(image["source"]["data"]).startswith(b"\x89PNG")
        prompt=block["text"]
    assert os.environ["TEST_CONFIG"]=="configured"
    assert prompt in ("first","second")
    if prompt=="second":
        assert ("resume" if kind=="codex" else "--resume") in sys.argv
        assert "1234-abcd" in sys.argv
    if kind=="codex":
        emit(dict(type="thread.started",thread_id="1234-abcd"))
        emit(dict(type="item.completed",item=dict(type="agent_message",text=prompt)))
        emit(dict(type="turn.completed",usage=dict(input_tokens=7,cached_input_tokens=2,output_tokens=1)))
    else:
        emit(dict(type="system",subtype="init",session_id="1234-abcd",model="fixture"))
        emit(dict(type="assistant",message={"content":[dict(type="text",text=prompt)]}))
        emit(dict(type="result",result=prompt,usage=dict(input_tokens=5,cache_read_input_tokens=2,output_tokens=1),total_cost_usd=0.01))
