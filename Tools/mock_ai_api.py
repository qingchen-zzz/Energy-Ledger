#!/usr/bin/env python3
"""OpenAI 兼容 mock 接口（仅云 Mac 本机/模拟器演示用，端口 8000）。
按 Energy 记账的 AI 动作协议模拟真实 API：
- 用户问「每周 + 饮食/花销」→ 返回正文 + ```json {"actions": [update_plan, plan_stats]}
  plan_stats 的金额从请求里的 recent_transactions 明细真实计算（本周、饮食类）。
- 用户问「连接」→ 返回「连接成功」（设置页「测试连接」用）。
- 其他 → 返回兜底提示文本。
"""
import json
import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

FOOD_KEYWORDS = ("餐饮", "饮食", "美食", "外卖", "早餐", "午餐", "晚餐", "奶茶", "咖啡", "零食", "水果", "宵夜")


def parse_transactions(user_content: str):
    marker = "以下是用户最近账单明细（JSON，transaction_id 可用于 update_transaction / delete_transactions）：\n"
    idx = user_content.find(marker)
    if idx < 0:
        return []
    rest = user_content[idx + len(marker):]
    end = rest.find("\n\n")
    text = rest[:end] if end >= 0 else rest
    try:
        return json.loads(text)
    except Exception:
        return []


def weekly_food_stats(txs):
    today = datetime.date.today()
    monday = today - datetime.timedelta(days=today.weekday())
    total = 0.0
    count = 0
    for t in txs:
        cat = (t.get("category") or "")
        if not any(k in cat for k in FOOD_KEYWORDS):
            continue
        try:
            d = datetime.datetime.strptime((t.get("date") or "")[:10], "%Y-%m-%d").date()
        except Exception:
            continue
        if d < monday:
            continue
        try:
            total += float(t.get("amount") or 0)
            count += 1
        except Exception:
            pass
    return total, count


def build_reply(user: str):
    txs = parse_transactions(user)
    today = datetime.date.today()
    if ("每周" in user or "一周" in user) and ("饮食" in user or "花销" in user or "统计" in user):
        total, count = weekly_food_stats(txs)
        days_left = 7 - today.weekday()
        stats = f"本周饮食支出 ¥{total:.2f}（{count} 笔），距本周结束还有 {days_left} 天"
        actions = {
            "actions": [
                {
                    "type": "update_plan",
                    "id": "custom-diet-weekly",
                    "title": "每周饮食花销",
                    "subtitle": "AI 统计 · 每周更新",
                    "detail": "每周统计饮食类支出总额与环比变化，超过上周 10% 时提醒你调整吃饭开销。",
                    "prompt": "统计我本周的饮食花销",
                    "icon": "fork.knife",
                },
                {"type": "plan_stats", "plan_id": "custom-diet-weekly", "text": stats},
            ]
        }
        body = (
            f"好的，已为你新增「每周饮食花销」跟进卡片，并按最近账单算了本周结果：饮食支出 ¥{total:.2f}（{count} 笔）。"
            f"之后随时点卡片上的提示词，我就会重新统计。\n\n```json\n"
            + json.dumps(actions, ensure_ascii=False)
            + "\n```"
        )
        return body
    if "连接" in user:
        return "连接成功"
    if "少花" in user or "省钱" in user:
        return (
            '{"opportunities": 2, "monthly_saving": 126.5, "summary": "餐饮与奶茶占比最高，压缩后每月约可少花 ¥126.5", '
            '"tips": ["奶茶每周限 2 杯", "外卖改成自炊 3 次/周"]}'
        )
    return f"收到。我这边有最近 {len(txs)} 条账单明细可用；想统计每周开销可以说「给我生成一个每周饮食花销的统计」。"


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if not self.path.endswith("/chat/completions"):
            self.send_response(404)
            self.end_headers()
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            body = json.loads(self.rfile.read(length) or b"{}")
        except Exception:
            self.send_response(400)
            self.end_headers()
            return
        msgs = body.get("messages", [])
        user = next((m.get("content", "") for m in reversed(msgs) if m.get("role") == "user"), "")
        content = build_reply(user)
        resp = {
            "id": "mock-1",
            "object": "chat.completion",
            "created": 0,
            "model": body.get("model", "mock"),
            "choices": [{"index": 0, "message": {"role": "assistant", "content": content}, "finish_reason": "stop"}],
        }
        data = json.dumps(resp, ensure_ascii=False).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        print(f"[mock] question={user[:40]!r}", flush=True)

    def log_message(self, fmt, *args):
        print("[mock]", fmt % args, flush=True)


if __name__ == "__main__":
    print("[mock] listening on 127.0.0.1:8000", flush=True)
    HTTPServer(("127.0.0.1", 8000), Handler).serve_forever()
