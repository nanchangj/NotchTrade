# NotchTrade

[中文](README.md) | [English](README.en.md)

一个用 **AppKit + Swift** 写的 macOS 看盘 / 纸面交易 / 研究终端：1/2/4 图工作区、指标与裸K结构、盘口深度热力图、盘口辅助提醒、R1 纸面账本和 R1 策略实验室。

> 重要：**只做纸面交易和研究，不接 API key、不下单、不碰真实资金。** 行情数据来自 Binance 公共现货接口。不构成投资建议。

## 功能

- **工作区**：1 / 2 / 4 图布局，当前窗格高亮，独立币种/周期/缩放/画线；滚轮缩放、拖动平移、双击复位。
- **品种**：BTC / ETH / SOL / BNB / XRP / DOGE / 黄金（PAXG/USDT 现货代理）。
- **图表**：蜡烛图 + 成交量；MA5/MA20、BOLL、缠论笔/中枢/线段、SMC OB/FVG、RSI(14)、MACD(12,26,9)、ATR(14)、自定义「潮汐 Tide」、裸K结构（HH/HL/LH/LL、BOS/CHoCH、S/R）。
- **画线**：水平线 / 趋势线，多图联动十字线。
- **自选分组**：全部 / 主流 / 黄金，点击切换当前图。
- **纸面交易**：做多/做空、1–130x、保证金/手续费/强平近似、止盈止损、R1 一键 20U 1x，纸面账户本地保存。
- **风控**：最大杠杆、日亏损限额；**连亏不设冷却期**，不会暂停手动单。
- **复盘**：权益曲线、关键指标、来源/品种/杠杆拆解、最近交易、CSV 导出。
- **R1 前向账本**：研究 A0/A1 与 NotchTrade 纸面执行写在同一份 `r1-forward.json`，事件日 / 30 天闸门、A0/A1 盈亏、纸面盈亏、历史记录。
- **R1 策略实验室**：用近 14/30/60 天 15m K 线回测 A0、A1*（ChanLite 近似）、A2*/A3*（研究草案）；只研究，不是前向账本。
- **比特币盘口深度热力图**：500 档现货挂单、1.5s 快照、约 90s 历史；绿买红卖、亮度=名义金额、白色价格轨迹、穿墙标记；悬停显示时间/价格桶/买卖盘金额。
- **盘口辅助**：买墙/卖墙、0–100 盘口倾斜分数、买卖失衡；主图墙线 + HUD。
- **盘口提醒**：接近买/卖墙、墙减弱、买卖失衡极端 → 告警中心 / 横幅 / 系统通知 / 声音。
- **告警中心**：到价提醒、接近强平/止损止盈、R1 新信号、SMC OB/FVG 回踩、盘口墙/失衡；提醒历史、声音开关、清空记录。
- **热图入口**：侧栏「热图」按钮或 `H`；NotchStats 也可从刘海打开（可选联动）。

## 环境要求

- macOS 13 Ventura 或更新
- Xcode Command Line Tools 或 Xcode
- Swift 5 工具链
- 能访问 `https://data-api.binance.vision`（Binance 公共现货数据）

## 构建与运行

```bash
git clone https://github.com/nanchangj/NotchTrade.git ~/NotchTrade
cd ~/NotchTrade
./scripts/build.sh           # 构建 build/NotchTrade.app 并安装到 ~/Applications
```

只构建、不安装、不启动：

```bash
BUILD_ONLY=1 ./scripts/build.sh
```

启动后点自选币种或黄金即可；`1–7` 切周期，`L` 切布局，`D` 画线，`C` 清除，`F` 全屏，`Tab` 切窗格，`H` 热图，`B` 盘口辅助，`P` 裸K，`A` ATR，`R`/`M`/`G` 指标副图。

## 数据与口径

- 行情 / 深度：`data-api.binance.vision`（Binance 现货公共 API）；黄金使用 **PAXG/USDT** 作为代理，不是 XAU/USD 现货。
- R1 研究：已收盘 15m 跌幅 ≤ −3% → 下一根开盘做多 → 120min 后开盘平；20U/笔 1x；5bps/边；不含杠杆、强平、滑点、资金费率。
- **A1***：用 NotchTrade 的 `ChanLite` 近似过滤；NotchStats 前向使用 `ChanEngine`，两者不会完全一致。
- **A2*/A3***：研究草案（15m 底/顶分型确认），原计划的 1m 分型版本未实现；可能与前一笔重叠。
- 前向账本在 `~/Library/Application Support/NotchStats/r1-forward.json`；NotchStats 研究侧会镜像 A0/A1 事件，并保留纸面字段。
- 热力图只记录打开窗口后的约 90 秒，不落盘；**不是清算/强平热力图**。
- 盘口提醒只是提醒去重（同一面墙 5 分钟内一次），不是交易冷却；不会暂停手动单。
- 回测样本可能很少；回测不是前向，历史表现不代表未来。**所有内容仅研究，不构成投资建议。**

## 可选联动：NotchStats

刘海板 **NotchStats** 是可选配套应用：可以从刘海面板直接打开 NotchTrade / BTC 热力图，并把当前币种/周期传过来。仓库：https://github.com/nanchangj/NotchStats

不安装 NotchStats 时，NotchTrade 可以独立运行；R1 研究镜像 / 热图刘海入口等联动功能不可用。

## 隐私

- 纸面账户、告警、R1 账本、设置都保存在本机（`~/Library/Application Support/NotchTrade`、`UserDefaults`、`~/Library/Application Support/NotchStats/r1-forward.json`）。
- 不包含 API key、券商账户、真实下单、资金划转。
- 不收集遥测。告警系统通知只在触发时发送本地通知。

## 已知限制

- 网络数据源是公开页面/接口，可能失效、延迟或被限流；当前环境访问合约/强平接口不稳定，因此没有清算热力图。
- 纸面强平为保证金耗尽近似；不模拟资金费率、滑点、部分成交。
- A2*/A3* 和 A0/A1* 的回测只是研究草案，不是已验证策略。
- 盘口辅助只反映 BTC 现货 500 档、±0.25% 和 $10 价格桶，不代表未来方向。
- 这是个人研究工具，不是生产级交易系统；请自行审查代码。

## 许可证

MIT — 见 [LICENSE](LICENSE)。

欢迎 Issue / PR。
