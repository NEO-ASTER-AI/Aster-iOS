#!/usr/bin/env python3
"""Private HTTPS fixture for native UI tests. No trust anchors in distributed apps."""
import contextlib
import hashlib
import http.client
import http.server
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]


def certificates(folder):
    extensions = """[req]
distinguished_name = dn
[dn]
[root]
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
[leaf]
authorityKeyIdentifier=keyid:always
subjectKeyIdentifier=hash
subjectAltName=DNS:localhost,IP:127.0.0.1
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
"""
    (folder / "test.conf").write_text(extensions)

    def run(*args):
        subprocess.run(["openssl", *args], cwd=folder, check=True, capture_output=True)

    run("req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes", "-days", "1",
        "-subj", "/CN=Aster local test", "-config", "test.conf", "-extensions", "root",
        "-keyout", "test.key", "-out", "test.pem")
    run("req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
        "-config", "test.conf", "-keyout", "server.key", "-out", "server.csr")
    run("x509", "-req", "-in", "server.csr", "-CA", "test.pem", "-CAkey", "test.key",
        "-set_serial", "2", "-sha256", "-days", "1", "-extensions", "leaf",
        "-extfile", "test.conf", "-out", "server.pem")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(folder / "server.pem", folder / "server.key")
    return context


class PairTest:
    """Only the isolated test gateway can issue a simulator invitation.
    Nothing distributed in Aster knows about this fixture."""
    def __init__(self, controller):
        self.controller = controller
        self.proof = secrets.token_hex(32)
        self.tickets = {}
        self.devices = []

    def invite(self):
        ticket = request("/v1/call", dict(method="invite", role="maintainer"), self.controller)
        self.tickets[ticket["id"]] = ticket["code"]
        return dict(id=ticket["id"], code=ticket["code"])

    def authorize(self, ticket, key):
        if ticket.get("name") != "Simulator" or ticket.get("id") not in self.tickets:
            return
        assert secrets.compare_digest(self.tickets.pop(ticket["id"]), ticket["code"])
        request("/v1/call", dict(method="status"), key["token"], expected=401)
        request("/v1/call", dict(method="authorize_device", id=key["id"],
                                 fingerprint=key["fingerprint"]), self.controller)
        self.devices.append(key)

    def close(self):
        for key in self.devices:
            request("/v1/call", dict(method="pair_revoke", id=key["id"]), self.controller)
            request("/v1/call", dict(method="status"), key["token"], expected=401)


class Proxy(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        test = getattr(self.server, "pair_test", None)
        if not test or self.path != "/fixture/invitation" or not secrets.compare_digest(
                self.headers.get("Authorization", ""), "Bearer " + test.proof):
            return self.send_error(404)
        body = json.dumps(test.invite()).encode()
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path not in ("/v1/call", "/v1/pair"):
            self.send_error(404)
            return
        size = int(self.headers.get("Content-Length", "0"))
        if not 0 < size < 9 * 1024 * 1024:
            self.send_error(413)
            return
        request = self.rfile.read(size)
        with contextlib.closing(http.client.HTTPConnection(*self.server.upstream, timeout=20)) as peer:
            peer.request("POST", self.path, request, {
                "Content-Type": "application/json", "Authorization": self.headers.get("Authorization", "")
            })
            response = peer.getresponse()
            content = response.read()
            if self.path == "/v1/pair" and response.status == 200 and hasattr(self.server, "pair_test"):
                self.server.pair_test.authorize(json.loads(request), json.loads(content)["data"])
            self.send_response(response.status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            with contextlib.suppress(BrokenPipeError, ConnectionResetError, ssl.SSLError):
                self.wfile.write(content)


def request(path, payload, token=None, expected=200):
    context = ssl.create_default_context(cafile=os.environ["ASTER_TEST_CA"])
    context.verify_flags |= ssl.VERIFY_X509_STRICT
    headers = {"Content-Type": "application/json"}
    if token is not None:
        headers["Authorization"] = "Bearer " + token
    with contextlib.closing(http.client.HTTPSConnection(
            "localhost", int(os.environ["ASTER_TEST_PORT"]), timeout=6, context=context)) as client:
        client.request("POST", path, json.dumps(payload), headers=headers)
        response = client.getresponse()
        assert response.status == expected, (path, response.status, expected)
        return json.loads(response.read()).get("data") if expected == 200 else None


def call(method, **kwargs):
    return request("/v1/call", dict(method=method, **kwargs), os.environ["ASTER_TEST_TOKEN"])


def enroll(controller, role="maintainer", variable="ASTER_TEST_TOKEN"):
    # Keep the test controller credential out of the mobile client and its test process.
    invitation = request("/v1/call", dict(method="invite", role=role), controller)
    ticket = dict(id=invitation["id"], code=invitation["code"], name="Aster UI test")
    device = request("/v1/pair", ticket)
    request("/v1/pair", ticket, expected=401)
    request("/v1/call", dict(method="status"), device["token"], expected=401)
    request("/v1/call", dict(method="authorize_device", id=device["id"],
                             fingerprint=device["fingerprint"]), controller)
    os.environ[variable] = device["token"]
    if os.environ.get("GITHUB_ACTIONS") == "true":
        print("::add-mask::" + device["token"], flush=True)
    assert request("/v1/call", dict(method="status"), device["token"])["role"] == role
    request("/v1/call", dict(method="devices"), device["token"], expected=403)
    return device["id"]


def revoke(controller, device, variable="ASTER_TEST_TOKEN"):
    request("/v1/call", dict(method="pair_revoke", id=device), controller)
    request("/v1/call", dict(method="status"), os.environ.pop(variable), expected=401)
    print("PASS: one-time enrollment, approval, restricted device and revocation", flush=True)


def start(folder, controller):
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        address, port = reserve.getsockname()
    (folder / "project").mkdir()
    subprocess.run(["git", "init", "-q"], cwd=folder / "project", check=True)
    (folder / "project" / "README.md").write_text("Draft")
    (folder / "server.toml").write_text(f"""listen="{address}:{port}"
database="test.sqlite"
parallel=2
[agents.local]
program="/bin/cat"
cwd="{folder}/project"
protocol="text"
timeout_secs=10
[agents.steering]
program="{sys.executable}"
args=["{ROOT}/tests/acp_steering.py"]
protocol="acp"
cwd="{folder}/project"
timeout_secs=120
[agents.writer]
program="{sys.executable}"
args=["{ROOT}/tests/acp_questions.py"]
protocol="acp"
cwd="{folder}/project"
timeout_secs=240
[agents.structured]
program="{sys.executable}"
args=["{ROOT}/tests/agent_events.py","claude"]
protocol="claude"
cwd="{folder}/project"
provider="fixture"
env={{TEST_CONFIG="configured"}}
timeout_secs=10
[access.local]
read_files=true
write_files=true
git=true
git_write=true
shell="/bin/sh"
""")
    process = subprocess.Popen(
        [ROOT / "target" / "debug" / "aster-server", "server.toml"], cwd=folder,
        env={**os.environ, "ASTER_TOKEN": controller})
    return (address, port), process


def workspace_activity(session):
    # Keep the workspace under test at the front even after another agent completes.
    call("pin", session=session, pinned=True)
    second = call("create", title="用量检查", agent="structured")["id"]
    call("submit", id=str(uuid.uuid4()), session=second, prompt="first")
    task = dict(id=str(uuid.uuid4()), name="检查清单", nodes=[
        dict(key="scope", step=dict(type="question", question="本次检查应包含哪些模块？"))
    ])
    flow = call("workflow", action=dict(op="save", workflow=task))
    run = call("workflow", action=dict(op="start", session=session, id=flow["id"],
                                      request_id=str(uuid.uuid4()), input=""))
    for _ in range(100):
        if (call("board")[0].get("question_run") == run["id"] and
                call("usage_report", days=7)["rows"]):
            return run["id"]
        time.sleep(0.1)
    raise AssertionError("missing question or usage data")


def run(folder, mode):
    controller = secrets.token_hex(24)
    os.environ["ASTER_TEST_CA"] = str(folder / "test.pem")
    tls = certificates(folder)
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Proxy) as gateway:
        gateway.socket = tls.wrap_socket(gateway.socket, server_side=True)
        os.environ["ASTER_TEST_PORT"] = str(gateway.server_port)
        gateway.upstream, process = start(folder, controller)
        thread = threading.Thread(target=gateway.serve_forever, daemon=True)
        thread.start()
        try:
            for _ in range(100):
                if process.poll() is not None:
                    raise RuntimeError("Server stopped during startup")
                try:
                    with socket.create_connection(gateway.upstream, timeout=0.3):
                        break
                except OSError:
                    time.sleep(0.08)
            device_id = enroll(controller)
            assert set(call("status")["agents"]) == {"local", "structured", "steering", "writer"}
            session = call("create", title="界面验收", agent="local")["id"]
            os.environ["ASTER_TEST_SESSION"] = session
            call("memory", session=session, action=dict(op="save", scope="session",
                 title="写作约定", text="Keep the review short."))
            if mode == "ios":
                run_id = workspace_activity(session)
                test = gateway.pair_test = PairTest(controller)
                environment = {**os.environ, "ASTER_PAIR_PROOF": test.proof}
                del environment["ASTER_TEST_TOKEN"]
                print("::add-mask::" + test.proof, flush=True)
                try:
                    subprocess.run(["bash", "integration.sh"], cwd=ROOT / "apps/ios", check=True, env=environment)
                    assert len(test.devices) == 1, "expected Keychain reconnect"
                    notices = request("/v1/call", dict(method="inbox"), test.devices[0]["token"])
                finally:
                    test.close()
                assert call("workflow", action=dict(op="inspect", run=run_id))["run"]["output"] == "core"
                assert any(notice["kind"] == "WorkflowQuestion" and notice["seen"] for notice in notices)
                runtime = next(p["runtime"] for p in call("status")["agent_details"] if p["name"] == "local")
                assert runtime["revision"] == 2 and runtime["enabled"]
                sid, = [row["session"]["id"] for row in call("board") if row["session"]["agent"] == "steering"]
                turn, = call("history", session=sid)
                receipt, = turn["steering"]
                assert receipt["text"] == "ReviewTests" and receipt["state"] == "injected"
                assert turn["state"] == "completed" and turn["output"] == "ready+accepted"
                writer, = [row["session"]["id"] for row in call("board") if row["session"]["agent"] == "writer"]
                answer, = call("history", session=writer)
                assert answer["output"] == "answer verified" and answer["questions"][0]["state"] == "accepted"
                print("PASS: workflow and agent answers, usage chart, drain, resume, and mid-turn instruction")
            elif mode == "check":
                test = gateway.pair_test = PairTest(controller)
                for proof, expected in [("invalid",404), (test.proof,200)]:
                    with contextlib.closing(http.client.HTTPSConnection(
                            "localhost", gateway.server_port, context=ssl.create_default_context(cafile=os.environ["ASTER_TEST_CA"]))) as peer:
                        peer.request("GET", "/fixture/invitation", headers={"Authorization":"Bearer "+proof})
                        response = peer.getresponse()
                        assert response.status == expected
                        if expected == 200:
                            ticket = json.loads(response.read())
                device = request("/v1/pair", dict(**ticket, name="Simulator"))
                assert request("/v1/call", dict(method="status"), device["token"])["role"] == "maintainer"
                request("/v1/pair", dict(**ticket, name="Simulator"), expected=401)
                test.close()
                print("PASS: simulator-only invitation, enrollment, approval, reuse denial and revocation")
                run_id = workspace_activity(session)
                assert call("board")[0]["session"]["id"] == session
                call("workflow", action=dict(op="answer", run=run_id, node="scope", text="core"))
                assert call("workspace", session=session, action=dict(op="read", path="README.md")) == "Draft"
                project = (ROOT / "apps/ios/project.yml").read_text()
                assert "CFBundleURLSchemes: [aster]" in project
                assert ".onOpenURL(perform: receive)" in (ROOT / "apps/ios/Sources/AsterApp.swift").read_text()
                revoke(controller, device_id)
                print("PASS: TLS fixture, Server, scoped memory and isolated iOS configuration")
                return
            else:
                raise ValueError("choose check or ios")
            tasks = call("history", session=session)
            assert any(t["state"] == "completed" and t.get("memories") and
                       "Keep the review short." in t["output"] for t in tasks), "task not received"
            assert (folder / "project" / "README.md").read_text() == "DraftReady", "approval missing"
            assert any(t["state"] == "completed" and t["decision"]
                       for t in call("approvals", session=session))
            revoke(controller, device_id)
            print("PASS: native HTTPS login, note selection, task execution, approval and file change")
        finally:
            gateway.shutdown()
            thread.join(timeout=3)
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="aster-native-") as folder_name:
        run(Path(folder_name).resolve(), sys.argv[1] if len(sys.argv) > 1 else "check")
