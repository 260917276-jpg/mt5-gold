# MT5 黄金量化运行环境（Wine + 浏览器可视化 + REST 桥）
#
# 设计原则：构建阶段只装“环境”（Wine、虚拟显示、浏览器 VNC、Windows Python），
# 不装 MT5 终端。终端首次启动时由使用者在浏览器里点击安装向导完成，
# 这样既避开了静默安装参数的不确定性，也让开户、登录这些必须人工的步骤有界面可用。
FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    WINEPREFIX=/opt/wineprefix \
    WINEARCH=win64 \
    WINEDEBUG=-all \
    WINEDLLOVERRIDES="mscoree=d;mshtml=d" \
    MT5_USER=mt5 \
    HOME=/home/mt5 \
    DISPLAY=:99

# ---------- 1. 基础依赖 + 官方 WineHQ + noVNC ----------
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl wget gnupg2 cabextract unzip procps \
        xvfb xauth x11vnc novnc websockify \
    && mkdir -pm755 /etc/apt/keyrings \
    && wget -q -O /etc/apt/keyrings/winehq-archive.key https://dl.winehq.org/wine-builds/winehq.key \
    && wget -q -NP /etc/apt/sources.list.d/ https://dl.winehq.org/wine-builds/debian/dists/bookworm/winehq-bookworm.sources \
    && dpkg --add-architecture i386 \
    && apt-get update \
    && apt-get install -y --install-recommends winehq-stable \
    && curl -fsSL -o /usr/local/bin/winetricks https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks \
    && chmod +x /usr/local/bin/winetricks \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# ---------- 2. 运行账号 ----------
RUN useradd --create-home --home-dir /home/mt5 --shell /bin/bash --uid 1000 ${MT5_USER} \
    && mkdir -p /opt/wineprefix "$WINEPREFIX/drive_c/Program Files" \
               /opt/bridge /var/log/mt5 /data \
    && chown -R ${MT5_USER}:${MT5_USER} /opt/wineprefix /opt/bridge /var/log/mt5 /data /home/mt5

USER ${MT5_USER}
WORKDIR /home/mt5

# ---------- 3. 初始化 Wine 前缀 + VC++ 运行库 ----------
# vcrun2022 是 MetaTrader5 Python 包编译扩展的硬依赖，缺了会 ImportError
RUN timeout 900 xvfb-run --auto-servernum wineboot --init && wineserver -w \
    && timeout 900 xvfb-run --auto-servernum winetricks --unattended vcrun2022 && wineserver -w \
    && echo "WINEPREFIX_READY"

# ---------- 4. 前缀内安装 Windows Python ----------
ARG PYTHON_VERSION=3.11.9
RUN curl -fsSL -o /tmp/python-setup.exe \
        https://www.python.org/ftp/python/${PYTHON_VERSION}/python-${PYTHON_VERSION}-amd64.exe \
    && timeout 900 xvfb-run --auto-servernum wine /tmp/python-setup.exe /quiet \
        InstallAllUsers=1 PrependPath=1 Include_doc=0 Include_tcltk=0 Include_test=0 \
    && wineserver -w \
    && rm -f /tmp/python-setup.exe \
    && timeout 120 wine python -V

# ---------- 5. Python 依赖 ----------
COPY --chown=mt5:mt5 requirements.txt /opt/bridge/requirements.txt
RUN timeout 900 xvfb-run --auto-servernum wine python -m pip install --no-cache-dir -r /opt/bridge/requirements.txt \
    && wineserver -w

COPY --chown=mt5:mt5 app.py /opt/bridge/app.py
COPY --chown=mt5:mt5 start.sh /opt/start.sh

USER root
RUN chmod 0755 /opt/start.sh && chown ${MT5_USER}:${MT5_USER} /opt/start.sh
USER ${MT5_USER}

# 6080 浏览器可视化（noVNC），8090 REST 桥
EXPOSE 6080 8090

HEALTHCHECK --interval=30s --timeout=5s --retries=5 --start-period=180s \
    CMD curl -fsS http://127.0.0.1:8090/health || exit 1

ENTRYPOINT ["/opt/start.sh"]
