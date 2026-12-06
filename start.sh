#!/bin/bash
# 启动顺序：虚拟显示 -> 浏览器可视化(noVNC) -> 终端(首次引导安装) -> REST 桥
set -e

export DISPLAY=:99
export WINEPREFIX=/opt/wineprefix
export WINEDEBUG=-all

MT5_EXE="$WINEPREFIX/drive_c/Program Files/MetaTrader 5/terminal64.exe"
SETUP=/opt/mt5setup.exe

echo "[1/5] 启动虚拟显示 Xvfb :99"
Xvfb :99 -screen 0 1440x900x24 -nolisten tcp &
sleep 2

echo "[2/5] 启动 VNC + noVNC（浏览器访问 6080）"
# x11vnc 只监听容器内回环，对外只暴露 noVNC
x11vnc -display :99 -forever -shared -localhost -rfbport 5900 -nopw \
  >/var/log/mt5/vnc.log 2>&1 &
sleep 1
websockify --web=/usr/share/novnc 6080 127.0.0.1:5900 \
  >/var/log/mt5/novnc.log 2>&1 &
sleep 1
echo "     可视化入口: http://<服务器IP>:6080/vnc.html"

echo "[3/5] 检查 MT5 终端"
if [ ! -f "$MT5_EXE" ]; then
  echo "     未检测到终端，进入首次引导安装"
  if [ ! -f "$SETUP" ]; then
    echo "     下载安装包..."
    curl -fsSL --retry 3 -m 600 -o "$SETUP" \
      https://download.mql5.com/cdn/web/metaquotes.software.corp/mt5/mt5setup.exe \
      || { echo "[FATAL] 安装包下载失败，请检查容器能否访问 download.mql5.com"; exit 1; }
  fi
  ls -l "$SETUP"
  echo "     已弹出安装向导，请在浏览器窗口中点击完成（约 1-2 分钟）"
  wine "$SETUP" >/var/log/mt5/setup.log 2>&1 &
  for i in $(seq 1 900); do
    if [ -f "$MT5_EXE" ]; then echo "     终端已就位"; break; fi
    sleep 2
  done
  wineserver -w || true
fi

if [ ! -f "$MT5_EXE" ]; then
  echo "[FATAL] 终端仍未安装，保持可视化窗口开放供人工处理"
  sleep infinity
fi

echo "[4/5] 启动 MT5 终端"
wine "$MT5_EXE" /portable >/var/log/mt5/terminal.log 2>&1 &
sleep 15

echo "[5/5] 启动 REST 桥 :${BRIDGE_PORT:-8090}"
exec wine python /opt/bridge/app.py
