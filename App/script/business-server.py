#!/usr/bin/env python3
"""Deterministic transport for the real WeiBei HTTP/Agent round trip; not a model."""
import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
from threading import Event
import time

parser = argparse.ArgumentParser()
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
answer_ready = Event()
feed_ready = Event()
download_ready = Event()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def do_GET(self):
        path = self.path.partition("?")[0]
        if path == "/v1/material":
            from urllib.parse import parse_qs, urlparse
            self.server.material_id = parse_qs(urlparse(self.path).query)["id"][0]
            self.send_response(204)
            self.end_headers()
            return
        if path in {"/v1/publish-update", "/v1/finish-download"}:
            (feed_ready if path.endswith("publish-update") else download_ready).set()
            self.send_response(204)
            self.end_headers()
            return
        if path in {"/v1/appcast.xml", "/v1/update.zip"}:
            file = args.output / Path(path).name
            if not file.is_file() or not feed_ready.wait(60):
                self.send_error(503)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/xml" if file.suffix == ".xml" else "application/zip")
            self.send_header("Content-Length", str(file.stat().st_size))
            self.end_headers()
            with file.open("rb") as stream:
                self.wfile.write(stream.read(file.stat().st_size // 2))
                if file.suffix == ".zip" and not download_ready.wait(60):
                    self.close_connection = True
                    return
                self.wfile.write(stream.read())
            return
        if self.path == "/v1/models" and self.headers.get("Authorization") != "Bearer catalyst-test-only":
            self.send_error(401)
            return
        if self.path in {"/v1/hold-answer", "/v1/continue-answer"}:
            if self.headers.get("Authorization") != "Bearer catalyst-test-only":
                self.send_error(401)
                return
            if self.path == "/v1/hold-answer":
                answer_ready.clear()
            else:
                answer_ready.set()
            self.send_response(204)
            self.end_headers()
            return
        body = json.dumps({"data": [{"id": "catalyst-local-check", "object": "model"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.headers.get("Authorization") != "Bearer catalyst-test-only":
            self.send_error(401)
            return
        size = int(self.headers.get("Content-Length", "0"))
        if not 0 < size <= 4_000_000:
            self.send_error(413)
            return
        payload = json.loads(self.rfile.read(size))
        messages = payload.get("messages", [])
        system = next((str(m.get("content", "")) for m in messages if m.get("role") == "system"), "")
        user = next((str(m.get("content", "")) for m in reversed(messages) if m.get("role") == "user"), "")
        tools = [m.get("tool_call_id") for m in messages if m.get("role") == "tool"]
        with (args.output / "requests.jsonl").open("a") as log:
            log.write(json.dumps({"path": self.path, "model": payload.get("model"), "fixture_auth": True,
                                  "roles": [m.get("role") for m in messages], "tool_results": tools,
                                  "question": user}, ensure_ascii=False) + "\n")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        def chunk(delta, finish=None):
            value = {"id": "check452", "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            self.wfile.write(("data: " + json.dumps(value, ensure_ascii=False) + "\n\n").encode())
            self.wfile.flush()

        try:
            item = re.search(r"WB452_ITEM=(\S+)", user)
            floating_rich = item is not None and "WB514_FLOATING_RICH" in user
            if "suggestion" in system and not payload.get("tools"):
                chunk({"content": json.dumps({"suggestion": "能按刚才那份资料再举个例子吗？我想看一下如果读到一半换去另一份资料，再回来时页面会停在哪儿，还有之前选中的那段文字会不会保留。"}, ensure_ascii=False)})
                chunk({}, "stop")
            elif getattr(getattr(self, "server", None),"material_id",None) and payload.get("tools") and ("第一页" in user or "第二页" in user):
                page = 2 if "第二页" in user else 1
                key = f"readpage{page}"
                current=next((m for m in reversed(messages) if m.get("tool_call_id")==key), None)
                if current is None:
                    chunk({"tool_calls":[{"index":0, "id":key, "type":"function","function":{"name":"weibei_course_read","arguments":json.dumps({"itemID":self.server.material_id,"page":page})}}]})
                    chunk({}, "tool_calls")
                else:
                    content=json.loads(current["content"])
                    text=" ".join(p["item"]["searchText"] for p in content["items"]).strip()
                    availability=content["coverage"][0]["availability"]
                    print("read-page",page,"status",availability,"body",text,flush=True)
                    assert availability==("indexing" if page==1 else "ready") and text
                    chunk({"content":text})
                    chunk({}, "stop")
            elif item and "read452" not in tools:
                chunk({"tool_calls": [{"index": 0, "id": "read452", "type": "function",
                    "function": {"name": "weibei_course_read", "arguments": json.dumps({"itemID": item[1]})}}]})
                chunk({}, "tool_calls")
            elif floating_rich and "floating514" not in tools:
                # A separate short answer exercises the actual floating native
                # text and render_ui attachment, without reusing the main fixture.
                chunk({"content": "WB514_FLOATING_BODY：行内公式 $x+1$。\n\n$$\\frac{1}{2}+\\frac{1}{2}=1$$\n\n"})
                chunk({"tool_calls": [{"index": 0, "id": "floating514", "type": "function",
                    "function": {"name": "render_ui", "arguments": json.dumps({
                        "id": "floating-compact-diagram",
                        "spec": {"items": [{"type": "mermaid", "code": "graph LR\nA[WB514_START] --> B[WB514_END]"}]},
                    })}}]})
                chunk({}, "tool_calls")
            else:
                if floating_rich:
                    answer = "浮窗公式与图示结束。\n\n【候选真实业务链路结束】"
                    step, delay = 40, 0.05
                elif "WB452_STOP" in user:
                    answer = "## 停止验证\n\n" + "正在输出的正文应完整保留。中文 café 👩🏽‍💻。\n\n" * 400
                    step, delay = 30, 0.06
                elif item:
                    # Slow CI must inspect the waiting state before the answer removes it.
                    if not answer_ready.wait(60):
                        print("waiting-state check did not release the answer", flush=True)
                        return
                    image = re.search(r"WB452_IMAGE=(\S+)", user)
                    answer = "## 资料与阅读位置\n\n这是通过原 HTTP 客户端、Agent 和资料读取工具收到的独立测试回答。\n\n"
                    read_result = next(m["content"] for m in messages if m.get("tool_call_id") == "read452")
                    for result_item in json.loads(read_result).get("items", []):
                        source = result_item.get("source") or {}
                        if label := source.get("label"):
                            answer += label + "\n\n"
                    answer += "保留第一段的显示对象，后续内容增长时继续读取同一段。\n\n"
                    answer += "行内公式 $E=mc^2$。\n\n$$\\int_0^1 x^2\\,dx=\\frac{1}{3}$$\n\n"
                    answer += "```swift\nlet 原始业务 = [\"资料\", \"会话\", \"笔记\"]\nprint(原始业务)\n```\n\n"
                    answer += "|操作|结果|\n|---|---|\n|读取|原资料工具|\n|保存|原笔记写入通道|\n\n"
                    if image:
                        answer += f"![候选独立图片]({image[1]})\n\n"
                    answer += "### 长正文\n\n" + "\n\n".join(f"第 {n+1} 段。保存来源、理解和阅读位置，不因继续输出丢失已经看过的文字。" for n in range(30))
                    answer += "\n\n【候选真实业务链路结束】"
                    step, delay = 40, 0.05
                else:
                    # The original runtime also requests a concise session title.
                    answer, step, delay = "候选阅读位置验证", 40, 0
                for offset in range(0, len(answer), step):
                    chunk({"content": answer[offset:offset + step]})
                    time.sleep(delay)
                chunk({}, "stop")
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            with (args.output / "requests.jsonl").open("a") as log:
                log.write(json.dumps({"client_cancelled": True}) + "\n")


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
endpoint = f"http://127.0.0.1:{server.server_port}/v1"
(args.output / "endpoint.txt").write_text(endpoint)
print(endpoint, flush=True)
server.serve_forever()
