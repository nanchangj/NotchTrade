# NotchTrade

[English](README.en.md) | [中文](README.md)

A macOS market-watching, paper-trading and research terminal built with **AppKit + Swift**: 1/2/4-chart workspace, indicators and price-action structure, BTC orderbook depth heatmap, orderbook wall alerts, R1 forward ledger and an R1 strategy lab.

> **Paper trading and research only. No API keys, no orders, no real funds.** Market data comes from Binance public spot endpoints. Not investment advice.

## Features

- **Workspace**: 1 / 2 / 4 panes, active pane highlight, per-pane symbol/interval/zoom/drawings; wheel zoom, drag pan, double-click reset.
- **Assets**: BTC / ETH / SOL / BNB / XRP / DOGE / Gold (PAXG/USDT spot proxy).
- **Charts**: candles + volume; MA5/MA20, BOLL, Chan pens/zhongshu/segments, SMC OB/FVG, RSI(14), MACD(12,26,9), ATR(14), custom "Tide" score, price-action structure (HH/HL/LH/LL, BOS/CHoCH, S/R).
- **Drawing**: horizontal / trend lines, linked crosshair across panes.
- **Watchlist groups**: All / Majors / Gold.
- **Paper trading**: long/short, 1–130x, margin/fees/liquidation approximation, SL/TP, one-click R1 20U 1x; local paper account.
- **Risk controls**: max leverage, daily loss limit; **no consecutive-loss cooldown** — manual orders are never paused by it.
- **Review**: equity curve, KPIs, breakdowns, recent trades, CSV export.
- **R1 forward ledger**: research A0/A1 and paper execution in one `r1-forward.json`; event-day / 30 gate, A0/A1 PnL, paper PnL, history.
- **R1 strategy lab**: 14/30/60-day 15m backtests of A0, A1* (ChanLite proxy), A2*/A3* (research drafts). Research only, not the forward ledger.
- **BTC orderbook depth heatmap**: 500 spot levels, 1.5s snapshots, ~90s history; green bids/red asks, brightness = notional, white price path, wall-cross markers, hover details.
- **Orderbook aux**: bid/ask walls, 0–100 bias score, imbalance; wall lines + HUD on the BTC chart.
- **Orderbook alerts**: near bid/ask wall, wall weakening, extreme imbalance → alert center / banner / system notification / sound.
- **Alert center**: price alerts, near liquidation/SL/TP, R1 signals, SMC OB/FVG retests, orderbook wall/imbalance; history, sound toggle, clear.
- **Heatmap entry**: sidebar `热图` button or `H`; NotchStats can also open it from the notch (optional).

## Requirements

- macOS 13 Ventura or newer
- Xcode Command Line Tools or Xcode
- Swift 5 toolchain
- Network access to `https://data-api.binance.vision` (Binance public spot data)

## Build & run

```bash
git clone https://github.com/nanchangj/NotchTrade.git ~/NotchTrade
cd ~/NotchTrade
./scripts/build.sh           # build build/NotchTrade.app and install to ~/Applications
```

Build only:

```bash
BUILD_ONLY=1 ./scripts/build.sh
```

Hotkeys: `1–7` interval, `L` layout, `D` draw, `C` clear, `F` fullscreen, `Tab` pane, `H` heatmap, `B` orderbook aux, `P` price action, `A` ATR, `R`/`M`/`G` indicator panels.

## Data & definitions

- Market / depth: `data-api.binance.vision` (Binance public spot). Gold uses **PAXG/USDT** as a proxy, not XAU/USD spot.
- R1 research: completed 15m return ≤ −3% → next open long → exit at +120min open; 20U/trade 1x; 5bps/side; no leverage/liquidation/slippage/funding.
- **A1***: `ChanLite` proxy; NotchStats' forward ledger uses `ChanEngine`, so results differ.
- **A2*/A3***: research drafts (15m bottom/top fractal confirmation); the original 1m-fractal versions are not implemented and trades may overlap.
- Ledger path: `~/Library/Application Support/NotchStats/r1-forward.json`; NotchStats mirrors A0/A1 events and keeps paper fields.
- Heatmap keeps only ~90s while the window is open; nothing is persisted. **It is not a liquidation heatmap.**
- Orderbook alerts are deduplicated (same wall once per 5 minutes), not a trading cooldown.
- Backtest samples can be small; backtests are not forward results. **Research only, not investment advice.**

## Optional companion: NotchStats

**NotchStats** is an optional notch dashboard companion: it can open NotchTrade / the BTC heatmap from the notch and pass the current symbol/interval. Repo: https://github.com/nanchangj/NotchStats

NotchTrade works standalone; NotchStats-only integration features (R1 mirror, notch heatmap entry) are unavailable without it.

## Privacy

- Paper account, alerts, R1 ledger and settings are stored locally.
- No API keys, brokerage credentials, real orders, or fund transfers.
- No telemetry. System notifications are local only.

## Known limitations

- Public data sources can fail, lag or rate-limit. Futures/liquidation data was unavailable in the author's environment, so there is no liquidation heatmap.
- Paper liquidation is a margin-exhaustion approximation; no funding, slippage, or partial fills.
- A2*/A3* and A0/A1* backtests are research drafts, not validated strategies.
- Orderbook aux only reflects 500 BTC spot levels, ±0.25% and $10 buckets; it does not predict direction.
- Personal research tool, not a production trading system; review the code before use.

## License

MIT — see [LICENSE](LICENSE).
