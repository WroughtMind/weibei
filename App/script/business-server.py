#!/usr/bin/env python3
"""Deterministic transport for the real WeiBei HTTP/Agent round trip; not a model."""
import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
from threading import Event
import time
from urllib.parse import parse_qs, urlsplit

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
        if path == "/v1/acceptance-source":
            if self.headers.get("Authorization") != "Bearer catalyst-test-only":
                self.send_error(401)
                return
            self.server.acceptance_source = parse_qs(urlsplit(self.path).query)["id"][0]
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
                chunk({"content": json.dumps({"suggestion": "车轮什么时候看起来静止？"}, ensure_ascii=False)})
                chunk({}, "stop")
            elif getattr(getattr(self,"server",None),"acceptance_source",None) and payload.get("tools") and ("跳变" in user or "失效" in user):
                broken = "失效" in user
                key = "missing-handout" if broken else "read-handout"
                material = "missing-" + self.server.acceptance_source if broken else self.server.acceptance_source
                found = next((m for m in reversed(messages) if m.get("tool_call_id") == key), None)
                if not found:
                    if not broken:
                        for s in ["## 峰值比平台高多少？\n\n", "先算出尖峰比平台高出的部分，", "再除以整个跳变的高度。\n\n", "$$ R = \\frac{h_{"]:
                            chunk({"content":s})
                            time.sleep(0.18)
                    chunk({"tool_calls":[{"index":0,"id":key,"type":"function","function":{
                        "name":"weibei_course_read", "arguments":json.dumps({"itemID":material,"page":2})}}]})
                    chunk({},"tool_calls")
                elif broken:
                    print("Deliberately unavailable document",str(found.get("content",""))[:250],flush=True)
                    chunk({"content":"没能读取这份讲义。我无法用它核对数值。"})
                    chunk({},"stop")
                else:
                    record=json.loads(found["content"])["items"][0]
                    label=record["source"]["label"]
                    text=record["item"]["searchText"]
                    print("Sample source",label,text[:220],flush=True)
                    assert "Gibbs" in text and "9%" in text
                    for s in ["max} - h_{0}}{\\Delta h} $$\n\n","第 2 页讲的是**吉布斯现象**。", "当项数增加，过冲比例趋近于 **9%**。",
                              label, "\n\n| 观察量 | 随项数增加 |\n", "| --- | --- |\n", "| 尖峰宽度 | 逐渐变窄 |\n", "| 相对高度 | 趋近 9% |", "\n\n尖峰会变窄，高度却不会降到零。"]:
                        chunk({"content":s})
                        time.sleep(0.26)
                    chunk({},"stop")
            elif "采样" in user or "混叠" in user:
                if "放慢" in user:
                    answer = """## 从时间轴开始

先在纸上画一根时间轴，标出等间隔的采样点。相邻两点之间的时间，叫作**采样间隔**。

### 试着算一次

每秒采样 8 次，相邻的点就相隔 0.125 秒。把频率加倍，间隔会缩短一半。

- 每秒 8 次，间隔是 125 毫秒。
- 每秒 16 次，间隔是 62.5 毫秒。

### 回到车轮

想象一根涂红的辐条。镜头只会在这些点上记录它的角度，两个点之间发生的事都没有被记录下来。

比如第一帧中红线正朝上，第二帧偏向左侧 10°。它有可能确实向左转了一点，也可能已经向右转了将近一整圈。

**缩短间隔有什么用？** 记录相同的运动时，间隔越短，每一帧之间漏掉的角度越小。这样就更容易判断车轮原本的方向了。"""
                elif "三种频率" in user:
                    answer = r"""## 先比较信号的最高频率

信号的最高频率是 **1 kHz**。用采样频率的一半作边界，就能判断它是否落在可还原的范围内。

| 采样频率 | 可保留的频率 | 结果 |
| --- | --- | --- |
| 1.5 kHz | 低于 750 Hz | 混叠 |
| 2 kHz | 低于 1 kHz | 临界 |
| 8 kHz | 低于 4 kHz | 充足 |

**临界点要当心。** 如果每次都正好采到过零点，一整段正弦波就只剩下一串零。"""
                elif "选中这句" in user:
                    answer = r"""**少了采样点，波形就有了多种解释。**

相机拍到的每一帧都是真的，连起来看，车轮却可能在倒转。这就是混叠。"""
                elif "长公式" in user:
                    answer = r"""## 从一圈的相位看混叠

两个信号的相位每次恰好多走整圈，采到的数值就会相同。

$$x[n] = \cos\left(2\pi\frac{f}{f_s}n+\phi\right) = \cos\left(2\pi\frac{f+kf_s}{f_s}n+\phi\right) = \cos\left(2\pi\frac{f}{f_s}n+2\pi kn+\phi\right)$$

| 原始信号频率 | 每秒采样次数 | 每次采样的相位差 | 观测频率 | 还原结果 |
| --- | --- | --- | --- | --- |
| 1 kHz | 8 kHz | 45° | 1 kHz | 可还原 |
| 7 kHz | 8 kHz | 315° | 1 kHz | 混叠 |

现在可以分别读到长公式的最后一项和表格最后一列。"""
                else:
                    answer = r"""## 为什么车轮会倒转？

电影每秒只记录有限张画面。假如车轮在两帧间转了 **350°**，下一帧看起来就像它向后退了 **10°**。

### 从画面回到信号

记录下来的只是离散的点。要从这些点找回原来的变化，采样频率要高于最高频率的两倍。

$$ f_s > 2 f_{\max} $$

- **采样太慢**，不同的频率会留下相同的点。
- **采样够快**，才能分清它们各自的节奏。

这就是混叠。"""
                # Pause the test stream while emphasis is open, so a real Stop click
                # exercises an interruption in the middle of a formatting token.
                slow = "放慢" in user
                limit = answer.index("采样间隔**") + len("采样间隔") if slow else len(answer)
                for offset in range(0, limit, 4):
                    chunk({"content": answer[offset:min(limit, offset + 4)]})
                    time.sleep(0.18 if slow else 0.055)
                if slow:
                    time.sleep(20)
                    chunk({"content": answer[limit:]})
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
