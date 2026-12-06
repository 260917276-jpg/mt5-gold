"""
MT5 REST 桥 —— 运行在 Wine 内的 Windows Python 上
只做一件事：把 MT5 终端的 Python API 包成 HTTP，让 Linux 侧的量化系统直接调用。

端点：
  GET  /health                     存活探测 + 终端连接状态
  GET  /account                    账户信息（余额、净值、杠杆）
  GET  /tick?symbol=XAUUSD         实时报价
  GET  /bars?symbol=XAUUSD&tf=M1&n=200   历史K线
  GET  /positions                  当前持仓
  POST /order                      市价下单（默认拒绝，需 ALLOW_TRADE=1）
  POST /close                      平仓（需 ALLOW_TRADE=1）
"""
import os
import time
import threading

from flask import Flask, request, jsonify
import MetaTrader5 as mt5

app = Flask(__name__)
_lock = threading.Lock()
_ready = {"ok": False, "msg": "not initialized"}

TF = {
    "M1": mt5.TIMEFRAME_M1, "M5": mt5.TIMEFRAME_M5, "M15": mt5.TIMEFRAME_M15,
    "M30": mt5.TIMEFRAME_M30, "H1": mt5.TIMEFRAME_H1, "H4": mt5.TIMEFRAME_H4,
    "D1": mt5.TIMEFRAME_D1,
}


def _init():
    """连接已在本机运行的终端。终端必须先起来，否则 initialize 会失败。"""
    for _ in range(30):
        if mt5.initialize():
            _ready["ok"] = True
            _ready["msg"] = "connected"
            return True
        _ready["msg"] = f"initialize failed: {mt5.last_error()}"
        time.sleep(3)
    return False


@app.get("/health")
def health():
    info = mt5.terminal_info()
    return jsonify({
        "ready": _ready["ok"],
        "msg": _ready["msg"],
        "terminal": bool(info and info.connected),
        "trade_allowed": bool(os.getenv("ALLOW_TRADE") == "1"),
    })


@app.get("/account")
def account():
    a = mt5.account_info()
    if a is None:
        return jsonify({"error": "no account", "detail": mt5.last_error()}), 503
    return jsonify({
        "login": a.login, "server": a.server, "currency": a.currency,
        "balance": a.balance, "equity": a.equity, "margin": a.margin,
        "margin_free": a.margin_free, "leverage": a.leverage,
        "profit": a.profit, "mode": "demo" if a.trade_mode == 0 else "real",
    })


@app.get("/tick")
def tick():
    s = request.args.get("symbol", "XAUUSD")
    if not mt5.symbol_select(s, True):
        return jsonify({"error": f"symbol not found: {s}"}), 404
    t = mt5.symbol_info_tick(s)
    if t is None:
        return jsonify({"error": "no tick"}), 503
    return jsonify({"symbol": s, "bid": t.bid, "ask": t.ask,
                    "time": t.time, "spread": round((t.ask - t.bid), 3),
                    "volume": t.volume})


@app.get("/bars")
def bars():
    s = request.args.get("symbol", "XAUUSD")
    tf = TF.get(request.args.get("tf", "M1"), mt5.TIMEFRAME_M1)
    n = min(int(request.args.get("n", 200)), 5000)
    if not mt5.symbol_select(s, True):
        return jsonify({"error": f"symbol not found: {s}"}), 404
    r = mt5.copy_rates_from_pos(s, tf, 0, n)
    if r is None:
        return jsonify({"error": "no bars"}), 503
    return jsonify({"symbol": s, "count": len(r), "bars": [
        {"t": int(x["time"]), "o": float(x["open"]), "h": float(x["high"]),
         "l": float(x["low"]), "c": float(x["close"]),
         "v": int(x["tick_volume"]), "spread": int(x["spread"])} for x in r
    ]})


@app.get("/positions")
def positions():
    ps = mt5.positions_get() or []
    return jsonify({"count": len(ps), "positions": [
        {"ticket": p.ticket, "symbol": p.symbol, "type": "buy" if p.type == 0 else "sell",
         "volume": p.volume, "price_open": p.price_open, "price_current": p.price_current,
         "sl": p.sl, "tp": p.tp, "profit": p.profit, "comment": p.comment} for p in ps
    ]})


def _check_trade():
    return os.getenv("ALLOW_TRADE") == "1"


@app.post("/order")
def order():
    if not _check_trade():
        return jsonify({"error": "trading disabled", "hint": "set ALLOW_TRADE=1"}), 403
    d = request.get_json(force=True, silent=True) or {}
    symbol = d.get("symbol", "XAUUSD")
    side = d.get("side", "buy")
    volume = float(d.get("volume", 0.01))
    sl = float(d.get("sl", 0) or 0)
    tp = float(d.get("tp", 0) or 0)
    magic = int(d.get("magic", 20261206))

    if not mt5.symbol_select(symbol, True):
        return jsonify({"error": f"symbol not found: {symbol}"}), 404
    tick = mt5.symbol_info_tick(symbol)
    price = tick.ask if side == "buy" else tick.bid
    req = {
        "action": mt5.TRADE_ACTION_DEAL, "symbol": symbol, "volume": volume,
        "type": mt5.ORDER_TYPE_BUY if side == "buy" else mt5.ORDER_TYPE_SELL,
        "price": price, "deviation": 20, "magic": magic,
        "comment": "quant-api", "type_time": mt5.ORDER_TIME_GTC,
        "type_filling": mt5.ORDER_FILLING_IOC,
    }
    if sl:
        req["sl"] = sl
    if tp:
        req["tp"] = tp
    with _lock:
        r = mt5.order_send(req)
    if r is None:
        return jsonify({"error": "order_send None", "detail": mt5.last_error()}), 503
    return jsonify({"retcode": r.retcode, "comment": r.comment,
                    "order": r.order, "price": r.price, "volume": r.volume,
                    "ok": r.retcode == mt5.TRADE_RETCODE_DONE})


@app.post("/close")
def close():
    if not _check_trade():
        return jsonify({"error": "trading disabled"}), 403
    d = request.get_json(force=True, silent=True) or {}
    ticket = int(d.get("ticket", 0))
    ps = mt5.positions_get(ticket=ticket)
    if not ps:
        return jsonify({"error": "position not found"}), 404
    p = ps[0]
    tick = mt5.symbol_info_tick(p.symbol)
    req = {
        "action": mt5.TRADE_ACTION_DEAL, "symbol": p.symbol, "volume": p.volume,
        "type": mt5.ORDER_TYPE_SELL if p.type == 0 else mt5.ORDER_TYPE_BUY,
        "position": ticket, "price": tick.bid if p.type == 0 else tick.ask,
        "deviation": 20, "magic": p.magic, "comment": "close-by-api",
        "type_time": mt5.ORDER_TIME_GTC, "type_filling": mt5.ORDER_FILLING_IOC,
    }
    with _lock:
        r = mt5.order_send(req)
    if r is None:
        return jsonify({"error": "close failed", "detail": mt5.last_error()}), 503
    return jsonify({"retcode": r.retcode, "ok": r.retcode == mt5.TRADE_RETCODE_DONE})


if __name__ == "__main__":
    _init()
    app.run(host="0.0.0.0", port=int(os.getenv("BRIDGE_PORT", "8090")), threaded=True)
