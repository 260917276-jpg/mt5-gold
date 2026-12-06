# MT5 黄金量化运行环境（Wine + 无头 X + REST 桥）
# 设计目标：把 MT5 终端与 Windows 版 Python API 一起封进镜像，
# 让 Linux 机器不装 Windows、不挂代理也能取到 XAUUSD 行情并下单。
#
# 技术路线与 MetaQuotes 官方 mt5linux.sh 一致：WineHQ + mt5setup.exe
FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    WINEPREFIX=/opt/wineprefix \
    WINEARCH=win64 \
    WINEDEBUG=-all \
    WINEDLLOVERRIDES="mscoree=d;mshtml=d" \
    MT5_USER=mt5 \
    HOME=/home/mt5 \
    DISPLAY=:99

# ---------- 1. 基础依赖 + 官方 WineHQ ----------
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl wget gnupg2 cabextract unzip procps \
        xvfb xauth x11vnc socat netcat-openbsd \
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
    && mkdir -p /opt/wineprefix "/opt/wineprefix/drive_c/Program Files/MetaTrader 5" \
               /opt/bridge /var/log/mt5 /data \
    && chown -R ${MT5_USER}:${MT5_USER} /opt/wineprefix /opt/bridge /var/log/mt5 /data /home/mt5

USER ${MT5_USER}
WORKDIR /home/mt5

# ---------- 3. 初始化 Wine 前缀 + VC++ 运行库 ----------
# vcrun2022 是 MetaTrader5 Python 包编译扩展的硬依赖，缺了会 ImportError
RUN xvfb-run --auto-servernum wineboot --init && wineserver -w \
    && xvfb-run --auto-servernum winetricks --unattended vcrun2022 && wineserver -w

# ---------- 4. 前缀内安装 Windows Python ----------
ARG PYTHON_VERSION=3.11.9
RUN curl -fsSL -o /tmp/python-setup.exe \
        https://www.python.org/ftp/python/${PYTHON_VERSION}/python-${PYTHON_VERSION}-amd64.exe \
    && xvfb-run --auto-servernum wine /tmp/python-setup.exe /quiet \
        InstallAllUsers=1 PrependPath=1 Include_doc=0 Include_tcltk=0 Include_test=0 \
    && wineserver -w \
    && rm -f /tmp/python-setup.exe

# ---------- 5. 安装 MT5 终端 ----------
# /auto 为静默安装；若某版本不认该参数，构建会在下一步的校验处失败而不是静默通过
RUN curl -fsSL -o /tmp/mt5setup.exe \
        https://download.mql5.com/cdn/web/metaquotes.software.corp/mt5/mt5setup.exe \
    && ls -l /tmp/mt5setup.exe \
    && xvfb-run --auto-servernum -s "-screen 0 1280x800x24" wine /tmp/mt5setup.exe /auto \
    && wineserver -w \
    && rm -f /tmp/mt5setup.exe \
    && ls -l "/opt/wineprefix/drive_c/Program Files/MetaTrader 5/terminal64.exe"

# ---------- 6. Python 依赖 ----------
COPY --chown=mt5:mt5 requirements.txt /opt/bridge/requirements.txt
RUN xvfb-run --auto-servernum wine python -m pip install --no-cache-dir -r /opt/bridge/requirements.txt \
    && wineserver -w

COPY --chown=mt5:mt5 app.py /opt/bridge/app.py
COPY --chown=mt5:mt5 start.sh /opt/start.sh

USER root
RUN chmod 0755 /opt/start.sh && chown ${MT5_USER}:${MT5_USER} /opt/start.sh
USER ${MT5_USER}

EXPOSE 8090

HEALTHCHECK --interval=30s --timeout=5s --retries=5 --start-period=120s \
    CMD curl -fsS http://127.0.0.1:8090/health || exit 1

ENTRYPOINT ["/opt/start.sh"]
