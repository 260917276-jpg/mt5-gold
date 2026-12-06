# MT5 黄金量化运行环境（无头容器版）

把 MetaTrader 5 终端连同 **Windows 版 Python API** 一起封进镜像，让 Linux 主机不装 Windows、
不依赖任何网络代理，也能直接读写 XAUUSD 行情并下单。

## 为什么需要这个东西

官方 `MetaTrader5` Python 包是 Windows 专用编译二进制，靠本机 IPC 跟终端通信，
没有 Linux 版。在 Linux 上只能用 Wine 模拟，而 Wine 里的终端又需要图形显示。
本镜像把这三件事（Wine + 虚拟显示 + 终端 + Python）一次性解决。

构建过程复刻 MetaQuotes 官方 `mt5linux.sh` 的路线：WineHQ + `mt5setup.exe`。

## 快速使用

```bash
docker pull ghcr.io/260917276-jpg/mt5-gold:latest

docker run -d --name mt5 \
  -p 8090:8090 \
  -e BRIDGE_PORT=8090 \
  -e ALLOW_TRADE=0 \
  ghcr.io/260917276-jpg/mt5-gold:latest

curl http://127.0.0.1:8090/health
curl "http://127.0.0.1:8090/tick?symbol=XAUUSD"
```

## 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/health` | 存活 + 终端连接状态 |
| GET | `/account` | 余额、净值、杠杆、账户类型 |
| GET | `/tick?symbol=XAUUSD` | 实时买卖价与点差 |
| GET | `/bars?symbol=XAUUSD&tf=M1&n=200` | 历史 K 线 |
| GET | `/positions` | 当前持仓 |
| POST | `/order` | 市价下单（需 `ALLOW_TRADE=1`） |
| POST | `/close` | 平仓（需 `ALLOW_TRADE=1`） |

**默认禁止交易。** 必须显式设置 `ALLOW_TRADE=1` 才会真实发单，这是防止回测代码误触发实盘的保护。

## 首次使用要先登录账户

镜像里没有预置账户。终端首次启动后需要用 VNC 进去登录一次：

```bash
docker run -d --name mt5 -p 8090:8090 -p 5900:5900 -e ENABLE_VNC=1 ...
# 然后本地：ssh -L 5900:127.0.0.1:5900 user@host，再用 VNC 客户端连 127.0.0.1:5900
```

登录信息保存在容器的 `WINEPREFIX` 里，挂载卷可持久化：

```bash
-v /srv/mt5/config:/opt/wineprefix
```

## 已知限制

1. **构建需要能访问 `download.mql5.com`**。GitHub Actions 的构建机在境外，天然满足；本地或国内机器构建会失败。
2. **Wine 不是原生环境**。终端的图形界面与部分 DLL 行为有差异，自动化（EA、算法交易）不受影响，但极端行情下的订单执行路径需要实测。
3. **镜像体积较大**（约 1.5–2GB），因为包含 Wine 前缀、Windows Python 和终端本体。
4. **不是无风险沙箱**。Wine 会运行任意 Windows 代码，容器内 root 不构成安全边界，请勿在共享主机上暴露 VNC 端口。

## 合规提示

MT5 上的 XAUUSD 属于境外经纪商差价合约（CFD）。按国家外汇管理局公开答复，
境内未批准任何机构开展或代理外汇按金业务，参与双方的权益不受法律保护。
本镜像只是技术工具，用于策略研究与模拟验证；真实资金交易的风险与合规后果由使用者自行承担。

## 许可

仅供学习与研究使用。
