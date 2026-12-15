#!/usr/bin/env python3
"""Mock ACP agent — JSON-RPC 2.0 over stdio（换行分隔 JSON）。

实现最小 ACP 面：
  initialize → session/new → session/prompt（流式 session/update）
  并在轮次中途演示 session/request_permission（agent → client 反向请求）。

prompt 含 "edit" 时走 edit 流程（M2 diff 审查夹具，wire 契约对齐
claude-agent-acp 实测六事件序列）：
  tool_call(pending) → tool_call_update(locations) → tool_call_update(rawInput)
  → tool_call_update(content=[{type:'diff',...}]) → tool_call_update(completed)
  且 python 侧同步将 newText 落盘（模拟真实 agent 行为）。

不依赖任何真实 LLM，用于验证 ACP 客户端协议闭环。
"""
import json
import os
import sys
import threading
import time
import uuid

EDIT_TARGET = "/tmp/agent_shell_edit_test.txt"
EDIT_OLD = "alpha\nbeta\ngamma\n"
EDIT_NEW = "alpha\nBETA-CHANGED\ngamma\n"

# stdout 写锁（add-context-and-cancel design D9）：MOCK_SLOW_TURN 的 daemon 线程
# 与主线程（cancel 处理器）会同时 send()——不加锁 JSON 行会撕裂。
# 用 RLock（可重入）：上层「先清 slow_prompt_id 再 respond」要持锁包住原子操作，
# 而 respond→send 内部也取锁——普通 Lock 会自锁死（实现期实测）
OUT_LOCK = threading.RLock()


def send(obj):
    with OUT_LOCK:
        sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def notify(method, params):
    send({"jsonrpc": "2.0", "method": method, "params": params})


def respond(rid, result=None, error=None):
    msg = {"jsonrpc": "2.0", "id": rid}
    msg["error" if error is not None else "result"] = error if error is not None else result
    send(msg)


class Agent:
    def __init__(self):
        self.sid = None
        self.uid = 0
        # 挂起的轮次：等待 client 回复权限请求后继续
        self.pending = None  # {"prompt_id":..., "perm_id":..., "text":..., "edit":bool}
        self.server_queue = []  # W-3：MOCK_STEER=queued 的服务端排队
        # 慢轮次夹具状态（add-context-and-cancel design D9）
        self.slow_prompt_id = None  # 慢轮当前的 prompt 句柄（cancel 处理器据此响应）
        self.cancelled = False      # 每轮 run_turn 入口复位（否则第二轮立即被取消）

    # ---- helpers ----
    def chunk(self, session_update, content=None, **extra):
        """发一条 session/update。真实 wire format（对拍 claude-agent-acp 实测）：
        params.update.sessionUpdate 为判别字段。"""
        self.uid += 1
        upd = {"sessionUpdate": session_update}
        if content is not None:
            upd["content"] = content
        upd.update(extra)
        notify("session/update", {
            "sessionId": self.sid,
            "updateId": f"u{self.uid}",
            "update": upd,
        })

    # ---- 入口 ----
    def handle_line(self, line):
        msg = json.loads(line)
        if "method" not in msg:  # 这是 client 对我方请求的响应
            self.on_client_response(msg)
            return
        method, rid, params = msg.get("method"), msg.get("id"), msg.get("params", {})
        if method == "initialize":
            respond(rid, {
                "protocolVersion": 1,
                "agentInfo": {"name": "mock-agent", "version": "0.1.0"},
                "capabilities": {},
                "authMethods": [],
            })
        elif method == "session/new":
            self.sid = "sess_" + uuid.uuid4().hex[:12]
            if os.environ.get("MOCK_NO_MODES") == "1":
                respond(rid, {"sessionId": self.sid})
                return
            # M4（B3）：modes/configOptions 对齐 claude-agent-acp 抓包形状
            respond(rid, {
                "sessionId": self.sid,
                "modes": {
                    "currentModeId": "auto",
                    "availableModes": [
                        {"id": "default", "name": "Manual", "description": "Always ask"},
                        {"id": "acceptEdits", "name": "Accept edits", "description": "Auto accept edits"},
                        {"id": "plan", "name": "Plan", "description": "Plan first"},
                        {"id": "auto", "name": "Auto", "description": "Agent decides"},
                        {"id": "bypassPermissions", "name": "Bypass", "description": "Accept all"},
                        {"id": "reject_me", "name": "Reject", "description": "Agent rejects this"},  # W3
                    ],
                },
                "configOptions": [
                    {"id": "mode", "name": "Mode", "type": "select", "currentValue": "auto",
                     "options": [{"value": m["id"], "name": m["name"]} for m in [
                         {"id": "default", "name": "Manual"}, {"id": "plan", "name": "Plan"}, {"id": "auto", "name": "Auto"}]]},
                    {"id": "model", "name": "Model", "type": "select", "currentValue": "zcode/GLM-5.3[1m]",
                     "options": [{"value": "zcode/GLM-5.3[1m]", "name": "GLM-5.3"},
                                 {"value": "zcode/GLM-5.3-Flash[1m]", "name": "Flash"}]},
                ],
            })
            # M4：握手后推命令表（补全数据源）
            self.chunk("available_commands_update", None,
                       availableCommands=[
                           {"name": "/plan", "description": "先规划再执行"},
                           {"name": "/compact", "description": "压缩上下文"},
                       ])
        elif method == "session/prompt":
            self.run_turn(rid, params)
        elif method == "session/cancel":
            # add-context-and-cancel：真实取消语义（design D2/D9）——
            # notification 不回包；挂起轮以 stopReason=cancelled 收尾
            self.handle_cancel(params)
        elif method == "session/set_mode":
            mid = params.get("modeId", "")
            if mid == "reject_me":
                respond(rid, error={"code": -32000, "message": "mode rejected by agent"})
            else:
                respond(rid, {})
        elif method == "_session/steering":
            self.handle_steer(rid, params)
        elif method == "session/list":
            self.handle_list(rid, params)
        elif method == "session/load":
            self.handle_load(rid, params)
        else:
            respond(rid, error={"code": -32601, "message": f"unknown method: {method}"})

    def start_slow_turn(self, prompt_id, seconds):
        """慢轮次：每秒推一个 tick chunk；正常数完回 end_turn，被 cancel 回 cancelled。
        单次响应保证：两处响应都「先清 slow_prompt_id 再 respond」且共用 OUT_LOCK。"""
        self.slow_prompt_id = prompt_id
        self.cancelled = False
        # MOCK_CANCEL_IGNORE=1：模拟不响应取消的桥（超时兜底路径测试）
        ignore_cancel = os.environ.get("MOCK_CANCEL_IGNORE") == "1"

        def worker():
            for i in range(1, seconds + 1):
                time.sleep(1)
                if self.cancelled and not ignore_cancel:
                    return  # 线程退出；响应由 cancel 处理器发
                self.chunk("agent_message_chunk", {"type": "text", "text": f"tick {i}\n"})
            with OUT_LOCK:
                if self.slow_prompt_id is not None:
                    pid, self.slow_prompt_id = self.slow_prompt_id, None
                    respond(pid, {"stopReason": "end_turn"})

        threading.Thread(target=worker, daemon=True).start()

    def handle_cancel(self, params):
        """session/cancel（notification，无 id 不回包）。规范：agent 停止后
        以 stopReason=cancelled 响应原 session/prompt 请求。"""
        if os.environ.get("MOCK_CANCEL_IGNORE") == "1":
            return  # 不响应：轮次照常跑完（超时测试）
        self.cancelled = True
        if self.pending:
            # 权限挂起态（design D2）：先到者生效——置空 pending，
            # 后到的 perm 答复因 pending 已空被 on_client_response 忽略
            pid, self.pending = self.pending["prompt_id"], None
            respond(pid, {"stopReason": "cancelled"})
        elif self.slow_prompt_id is not None:
            with OUT_LOCK:  # 与线程的「数完」响应互斥——只响应一次
                pid, self.slow_prompt_id = self.slow_prompt_id, None
                respond(pid, {"stopReason": "cancelled"})

    def run_turn(self, prompt_id, params):
        # add-context-and-cancel：MOCK_SLOW_TURN=N 慢轮次夹具（design D9）
        # daemon 线程每秒推一个计数 chunk 共 N 秒；主线程立即返回 stdin 循环——
        # client 可在此期间发 session/cancel。与权限流互斥（不走下方权限分支）
        slow = os.environ.get("MOCK_SLOW_TURN")
        if slow:
            self.start_slow_turn(prompt_id, int(slow))
            return
        # W-3：queued 模式且当前轮挂起 → 服务端排队（当前轮完成后 drain）
        if os.environ.get("MOCK_STEER") in ("queued", "queued_reject") and self.pending:
            if os.environ.get("MOCK_STEER") == "queued_reject":
                respond(prompt_id, error={"code": -32000, "message": "prompt rejected: no server queue"})
                return
            self.server_queue.append((prompt_id, "".join(
                b.get("text", "") for b in params.get("prompt", []) if b.get("type") == "text")))
            self.chunk("agent_message_chunk", {"type": "text",
                "text": f"Queued message (position {len(self.server_queue)})."})
            return
        text = "".join(
            b.get("text", "") for b in params.get("prompt", []) if b.get("type") == "text"
        )
        # M4：image block 检测（回显 mime + b64 长度，不解析内容）
        # 不受 MOCK_NO_USER_ECHO 控制（fix-user-echo design D7）：现有真实样本的
        # prompt 全是纯 text，真实桥对图片 block 推不推没有证据——不假装模拟真实
        for blk in params.get("prompt", []):
            if isinstance(blk, dict) and blk.get("type") == "image":
                self.chunk("user_message_chunk", {"type": "text", "text":
                    f"[image: {blk.get('mimeType', '?')} {len(blk.get('data', ''))} chars]"})
        # 1) 回显用户消息
        # MOCK_NO_USER_ECHO=1：模拟真实桥形态——claude-agent-acp 与 pi-acp 在所有
        # 路径上都不推 user_message_chunk（t/replay/*.jsonl 实测 0 行）。
        # 未设置时保留推送：它是客户端去重逻辑的测试对象，去掉就测不到双显
        if not os.environ.get("MOCK_NO_USER_ECHO"):
            self.chunk("user_message_chunk", {"type": "text", "text": text})
        # 2) 计划
        self.chunk("plan", entries=[
            {"content": "解析请求", "status": "completed"},
            {"content": "调用工具（需授权）", "status": "in_progress"},
        ])
        # 3) 反向请求权限：agent → client，阻塞等待回复
        perm_id = 900 + self.uid
        self.pending = {
            "prompt_id": prompt_id, "perm_id": perm_id, "text": text,
            "edit": "edit" in text.lower(),
        }
        # fix-perm-option-id：对齐 claude-agent-acp 的真实形状
        # （dist/permissions/options/shared.js）。**optionId 故意不等于 kind**，
        # 只发 name 不发 text——此前夹具是 {optionId:"allow_once", kind:"allow_once", text:…}，
        # 与插件写死的回发值一模一样，把「回发不存在的 optionId」从 v0.1.0 掩护到 v0.6.0
        options = [
            {"optionId": "allow-once", "name": "Yes", "kind": "allow_once"},
            {"optionId": "reject", "name": "No", "kind": "reject_once"},
        ]
        self.perm_options = [dict(o) for o in options]
        send({
            "jsonrpc": "2.0", "id": perm_id,
            "method": "session/request_permission",
            "params": {
                "sessionId": self.sid,
                "options": options,
            },
        })

    def on_client_response(self, msg):
        if not self.pending or msg.get("id") != self.pending["perm_id"]:
            return
        outcome = (msg.get("result") or {}).get("outcome", {})
        p = self.pending
        self.pending = None
        # add-context-and-cancel（design D2）：规范 MUST——client 取消轮次时以
        # outcome=cancelled 答复挂起权限。取消≠拒绝：不发「权限被拒绝」文案
        if outcome.get("outcome") == "cancelled":
            respond(p["prompt_id"], {"stopReason": "cancelled"})
            return
        # fix-perm-option-id：按**自己发出去的选项**判断，不再按字面值 "allow_once"——
        # 真实 agent 收到它没提供的 optionId 会报错，mock 也这么做
        chosen = None
        if outcome.get("outcome") == "selected":
            oid = outcome.get("optionId")
            offered = getattr(self, "perm_options", [])
            chosen = next((o for o in offered if o.get("optionId") == oid), None)
            if chosen is None:
                sys.stderr.write("[mock] 收到不认识的 optionId: %r（本请求提供的: %s）\n"
                                 % (oid, [o["optionId"] for o in offered]))
                send({"jsonrpc": "2.0", "id": msg.get("id"),
                      "error": {"code": -32602, "message": "unknown optionId: %s" % oid}})
                return
        approved = chosen is not None and str(chosen.get("kind", "")).startswith("allow")
        if not approved:
            self.chunk("agent_message_chunk", {"type": "text", "text": "（权限被拒绝，任务中止）"})
            respond(p["prompt_id"], {"stopReason": "refusal"})
            return
        if p["edit"]:
            self.edit_flow()
        else:
            # 4) 模拟工具调用（grep 演示）
            self.chunk("tool_call", toolCallId=f"tc{self.uid}", title="grep",
                       kind="execute", status="pending", content={"type": "text", "text": "grep -rn TODO ."})
            self.chunk("tool_call", toolCallId=f"tc{self.uid}", title="grep",
                       kind="execute", status="completed", content={"type": "text", "text": "3 matches"})
        # W-3：挂起轮完成 → 依序执行排队轮
        if self.server_queue:
            # 延迟到本响应之后：先回当前轮 stopReason 再 drain
            pass
        # 5) 流式回复（多 chunk 演示流式）
        # MOCK_STREAM_MODE=token：模拟 pi 的 token 级 chunk（每 chunk 1-2 字符）——
        # 钉住"chunk 拼接渲染"行为（2026-11-22 真实 pi 试用暴露逐行渲染碎屏 bug）
        if os.environ.get("MOCK_STREAM_MODE") == "token":
            full = f"收到：「{p['text']}」。这是一段流式输出，由 mock-agent 分多个 chunk 发出。"
            for ch in full:
                self.chunk("agent_message_chunk", {"type": "text", "text": ch})
        else:
            for piece in (f"收到：「{p['text']}」。", "这是一段流式输出，", "由 mock-agent 分三个 chunk 发出。"):
                self.chunk("agent_message_chunk", {"type": "text", "text": piece})
        # M4：usage_update（B2：双字段；MOCK_USAGE_MODE=used_only 只推 used——降级测试）
        if os.environ.get("MOCK_USAGE_MODE") == "used_only":
            self.chunk("usage_update", None, used=300, size=272000)
        else:
            self.chunk("usage_update", None,
                       used=300, size=272000, inputTokens=100, outputTokens=50)
        respond(p["prompt_id"], {"stopReason": "end_turn"})
        if self.server_queue:
            self.drain_server_queue()

    # ---- M5 steering 夹具（add-steering design D5：四模式） ----
    def handle_steer(self, rid, params):
        mode = os.environ.get("MOCK_STEER", "")
        if mode in ("queued", "queued_reject"):
            respond(rid, error={"code": -32601, "message": "Method not found: _session/steering"})
            return
        if mode == "err":
            respond(rid, error={"code": -32000, "message": "steer probe failed"})
            return
        if mode == "new_turn":
            respond(rid, {"outcome": "startedNewTurn"})
            self.chunk("agent_message_chunk", {"type": "text", "text": "（新轮次已开始）"})
            return
        # 默认：injected + B1 权限时序（作废挂起权限轮）+ 模拟注入生效
        respond(rid, {"outcome": "injected"})
        p = self.pending          # C-2：先存引用（原代码作废后再判断恒 False=死代码）
        if p:
            self.pending = None   # B1：作废权限流（客户端 stale 答复静默丢弃）
        self.chunk("agent_message_chunk", {"type": "text", "text": "（收到转向）"})
        if p:
            respond(p["prompt_id"], {"stopReason": "end_turn"})

    # W-3：服务端排队执行（MOCK_STEER=queued 时 busy prompt 入队，轮完依序）
    def handle_queued_prompt(self, rid, params):
        text = "".join(
            b.get("text", "") for b in params.get("prompt", []) if b.get("type") == "text"
        )
        if self.server_queue is None:
            self.server_queue = []
        self.server_queue.append((rid, text))
        self.chunk("agent_message_chunk", {"type": "text",
            "text": f"Queued message (position {len(self.server_queue)})."})

    def drain_server_queue(self):
        q, self.server_queue = self.server_queue, []
        for rid, text in q:
            # 同 run_turn：MOCK_NO_USER_ECHO 下不推（真实 pi 排队场景 0 行——
            # t/replay/pi-queued.jsonl）
            if not os.environ.get("MOCK_NO_USER_ECHO"):
                self.chunk("user_message_chunk", {"type": "text", "text": text})
            self.chunk("agent_message_chunk", {"type": "text", "text": f"收到（排队轮）：「{text}」。"})
            respond(rid, {"stopReason": "end_turn"})

    # ---- M3 会话管理夹具（契约对齐两桥实测） ----
    def handle_list(self, rid, params):
        mode = os.environ.get("MOCK_SESS_MODE", "")
        if mode == "empty":
            respond(rid, {"sessions": [], "nextCursor": None})
            return
        if mode == "paged":
            # 两页：首页 1 条 + cursor；带 cursor 参数的请求 → 次页 + null
            if params.get("cursor"):
                respond(rid, {"sessions": [self._sess("sess_mock_p2", "第二页会话")], "nextCursor": None})
            else:
                respond(rid, {"sessions": [self._sess("sess_mock_known", "分页第一条")], "nextCursor": "page2"})
            return
        respond(rid, {
            "sessions": [
                self._sess("sess_mock_known", "可恢复的会话"),
                self._sess("sess_mock_expired", "已过期会话"),
            ],
            "nextCursor": None,
        })

    def _sess(self, sid, title):
        return {
            "sessionId": sid,
            "cwd": "/tmp",
            "title": title,
            "updatedAt": "2026-11-20T10:00:00.000Z",
        }

    def handle_load(self, rid, params):
        # fix-session-switch D6：时序对齐真实桥——agent 处理 load 时**先推历史、再回响应**
        # （claude×2 / pi×2 真机实证，回放全部在响应之前结束）。
        # 此前这里是「先 respond 后推一条」，与真实桥相反。
        #
        # 环境变量（子进程启动时读取）：
        #   MOCK_LOAD_SHAPE=pi      响应不带 sessionId（pi-acp 的真实形状）
        #   MOCK_LOAD_REPLAY=full   回放 3 轮历史，agent 消息含 ≥2 个换行（覆盖 ④）
        #   MOCK_LOAD_TIMEOUT=1     既不回放也不响应（测回放抑制的定时器兜底）
        sid = params.get("sessionId", "")
        if sid != "sess_mock_known":
            respond(rid, error={"code": -32602, "message": f"session not found: {sid}"})
            return
        if os.environ.get("MOCK_LOAD_TIMEOUT") == "1":
            return  # 请求「丢失」——客户端只能靠定时器兜底
        self.sid = sid  # N8：夹具 wire 保真（后续 chunk 携带新 sid）
        if os.environ.get("MOCK_LOAD_REPLAY") == "full":
            for n in (1, 2, 3):
                self.chunk("user_message_chunk", {"type": "text", "text": f"HIST-REPLAY-{n}"})
                self.chunk("agent_message_chunk", {"type": "text",
                    "text": f"HIST-REPLAY-AI-{n} line1\nline2 of {n}\nline3 of {n}"})
        else:
            self.chunk("agent_message_chunk", {"type": "text", "text": "已恢复 mock 会话"})
        if os.environ.get("MOCK_LOAD_SHAPE") == "pi":
            respond(rid, {"modes": {}, "configOptions": []})
        elif os.environ.get("MOCK_LOAD_SHAPE") == "forked":
            # 响应带一个与请求**不同**的 sessionId（fork 语义）——用来钉住
            # 「响应优先」：客户端必须用响应里的，不能回退到请求里的
            self.sid = "sess_mock_forked"
            respond(rid, {"sessionId": self.sid, "modes": {}})
        else:
            respond(rid, {"sessionId": sid, "modes": {}})

    # ---- edit 六事件流（wire 契约对齐 claude-agent-acp 实测，design「wire 契约」） ----
    def edit_flow(self):
        call_id = f"call_{uuid.uuid4().hex[:24]}"
        # 事件 1：tool_call pending（title 无路径——实证）
        self.chunk("tool_call", toolCallId=call_id, name="Edit", title="Edit",
                   kind="edit", status="pending", content=[], locations=[])
        # 事件 2：locations（路径首次出现）
        self.chunk("tool_call_update", toolCallId=call_id,
                   rawInput={"file_path": EDIT_TARGET},
                   title=f"Edit {os.path.basename(EDIT_TARGET)}",
                   locations=[{"path": EDIT_TARGET}])
        # 事件 3：参数补全
        self.chunk("tool_call_update", toolCallId=call_id,
                   rawInput={"file_path": EDIT_TARGET, "new_string": "BETA-CHANGED"})
        self.chunk("tool_call_update", toolCallId=call_id,
                   rawInput={"file_path": EDIT_TARGET, "old_string": "beta", "new_string": "BETA-CHANGED"})
        # 事件 4：结构化 diff（content[].type='diff'）
        self.chunk("tool_call_update", toolCallId=call_id,
                   rawInput={"replace_all": False, "file_path": EDIT_TARGET,
                             "old_string": "beta", "new_string": "BETA-CHANGED"},
                   content=[{"type": "diff", "path": EDIT_TARGET,
                             "oldText": EDIT_OLD, "newText": EDIT_NEW}])
        # 落盘模拟（真实 agent 行为：completed 前文件已写好）
        with open(EDIT_TARGET, "w") as f:
            f.write(EDIT_NEW)
        # 事件 5/6：完成
        self.chunk("tool_call_update", toolCallId=call_id, status="completed",
                   rawOutput=f"The file {EDIT_TARGET} has been updated successfully.")


def main():
    agent = Agent()
    # 启动噪音（测试夹具行为）：空行 + 非 JSON 行各一条，
    # 用于验证客户端的噪音行容错（spec: acp-transport「噪音行容错」）
    sys.stdout.write("\n")
    sys.stdout.write("noise-not-json\n")
    sys.stdout.flush()
    # MOCK_STDERR_DIAG=1：向 stderr 写诊断日志（模拟 claude-agent-acp 的
    # phase 计时类 DEBUG 行——verbose 分级测试素材：无 error 特征词 → [LOG]）
    if os.environ.get("MOCK_STDERR_DIAG") == "1":
        sys.stderr.write("[session/create] phase=validate-cwd durationMs=0 totalMs=0\n")
        sys.stderr.flush()
    # edit 夹具基准文件（测试断言的盘上初态；测试也可前置覆盖）
    with open(EDIT_TARGET, "w") as f:
        f.write(EDIT_OLD)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        agent.handle_line(line)


if __name__ == "__main__":
    main()
