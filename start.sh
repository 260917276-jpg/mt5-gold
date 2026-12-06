#!/bin/bash
# 容器启动流程：虚拟显示 -> MT5 终端 -> REST 桥
set -e

export DISPLAY=:99
export WINEPREFIX=/opt/wineprefix
export WINEDEBUG=-all

echo "[1/4] 启动虚拟显示 Xvfb :99"
Xvfb :99 -screen 0 1280x800x24 -nolisten tcp &
XPID=$!
sleep 2

# 可选：需要人肉看盘时打开 VNC（ENABLE_VNC=1）
if [ "${ENABLE_VNC:-0}" = "1" ]; then
  echo "[*] 启动 x11vnc 监听 5900（仅建议经 SSH 隧道访问）"
  x11vnc -display :99 -forever -shared -nopw -listen 0.0.0.0 -rfbport 5900 >/var/log/mt5/vnc.log 2>&1 &
fi

echo "[2/4] 启动 MT5 终端"
MT5_EXE="/opt/wineprefix/drive_c/Program Files/MetaTrader 5/terminal64.exe"
if [ ! -f "$MT5_EXE" ]; then
  echo "[FATAL] 终端不存在: $MT5_EXE（构建阶段安装失败）"
  exit 1
fi
wine "$MT5_EXE" /portable >/var/log/mt5/terminal.log 2>&1 &
TPID=$!

# 等终端把 IPC 通道建起来，太早调 initialize 会失败
echo "[3/4] 等待终端就绪"
for i in $(seq 1 30); do
  if wineserver -w 2>/dev/null; then :; fi
  sleep 2
  if pgrep -f terminal64.exe >/dev/null; then
    echo "      终端进程已起（第 ${i} 次探测）"
    sleep 5
    break
  fi
done

echo "[4/4] 启动 REST 桥 :${BRIDGE_PORT:-8090}"
exec wine python /opt/bridge/app.py
