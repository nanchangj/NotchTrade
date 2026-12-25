import Cocoa

// NotchTrade — 独立看盘终端 v1
// 公开行情数据（Binance data-api），只看盘/研究，不接 API key、不下单、不碰资金。

let BG = NSColor(calibratedRed: 0.045, green: 0.055, blue: 0.075, alpha: 1)
let PANEL = NSColor(calibratedRed: 0.085, green: 0.10, blue: 0.13, alpha: 1)
let PANEL2 = NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.17, alpha: 1)
let GRID = NSColor.white.withAlphaComponent(0.065)
let MUTED = NSColor.white.withAlphaComponent(0.42)
let ACCENT = NSColor(calibratedRed: 0.20, green: 0.82, blue: 0.95, alpha: 1)
let UP = NSColor(calibratedRed: 0.22, green: 0.84, blue: 0.58, alpha: 1)
let DOWN = NSColor(calibratedRed: 0.98, green: 0.42, blue: 0.48, alpha: 1)
let GOLD = NSColor(calibratedRed: 0.98, green: 0.76, blue: 0.28, alpha: 1)

let SYMBOLS = ["BTCUSDT", "ETHUSDT", "SOLUSDT", "BNBUSDT", "XRPUSDT", "DOGEUSDT", "PAXGUSDT"]
let INTERVALS = ["1m", "5m", "15m", "30m", "1h", "4h", "1d"]
let NAMES: [String: String] = ["BTCUSDT": "BTC", "ETHUSDT": "ETH", "SOLUSDT": "SOL", "BNBUSDT": "BNB", "XRPUSDT": "XRP", "DOGEUSDT": "DOGE", "PAXGUSDT": "黄金"]
func fmtPrice(_ v: Double) -> String {
    let nf = NumberFormatter()
    nf.numberStyle = .decimal
    nf.locale = Locale(identifier: "en_US")
    nf.usesGroupingSeparator = true
    nf.minimumFractionDigits = 0
    nf.maximumFractionDigits = v >= 1000 ? 1 : (v >= 1 ? 2 : 5)
    return nf.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v)
}

struct KBar {
    var ts: Int
    var open, high, low, close, volume: Double
}
struct Ticker24 {
    let symbol: String
    let price: Double
    let pct: Double
    let high: Double
    let low: Double
    let quoteVolume: Double
}

enum MarketData {
    static let base = "https://data-api.binance.vision/api/v3"
    static func get(_ url: String, timeout: TimeInterval = 12) -> Data? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var result: Data?
        URLSession.shared.dataTask(with: req) { data, _, _ in result = data; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + timeout + 2)
        return result
    }

    static func klines(symbol: String, interval: String, limit: Int = 500) -> [KBar] {
        guard let data = get("\(base)/klines?symbol=\(symbol)&interval=\(interval)&limit=\(limit)"),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else { return [] }
        var bars: [KBar] = []
        for k in arr {
            guard k.count >= 6,
                  let ts = (k[0] as? NSNumber)?.intValue,
                  let o = (k[1] as? NSString)?.doubleValue,
                  let h = (k[2] as? NSString)?.doubleValue,
                  let l = (k[3] as? NSString)?.doubleValue,
                  let c = (k[4] as? NSString)?.doubleValue,
                  let v = (k[5] as? NSString)?.doubleValue else { continue }
            bars.append(KBar(ts: ts / 1000, open: o, high: h, low: l, close: c, volume: v))
        }
        return bars
    }

    static func tickers(_ symbols: [String]) -> [String: Ticker24] {
        let list = "[" + symbols.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        guard let esc = list.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let data = get("\(base)/ticker/24hr?symbols=\(esc)"),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var out: [String: Ticker24] = [:]
        for o in arr {
            guard let s = o["symbol"] as? String,
                  let p = Double(o["lastPrice"] as? String ?? ""),
                  let pct = Double(o["priceChangePercent"] as? String ?? ""),
                  let hi = Double(o["highPrice"] as? String ?? ""),
                  let lo = Double(o["lowPrice"] as? String ?? ""),
                  let qv = Double(o["quoteVolume"] as? String ?? "") else { continue }
            out[s] = Ticker24(symbol: s, price: p, pct: pct, high: hi, low: lo, quoteVolume: qv)
        }
        return out
    }

    static func depth(symbol: String, limit: Int = 8) -> (bids: [(Double, Double)], asks: [(Double, Double)]) {
        guard let data = get("\(base)/depth?symbol=\(symbol)&limit=\(limit)"),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bids = o["bids"] as? [[Any]], let asks = o["asks"] as? [[Any]] else { return ([], []) }
        func parse(_ arr: [[Any]]) -> [(Double, Double)] {
            arr.compactMap { row in
                guard row.count >= 2, let p = (row[0] as? NSString)?.doubleValue, let q = (row[1] as? NSString)?.doubleValue else { return nil }
                return (p, q)
            }
        }
        return (parse(bids), parse(asks))
    }
}


// MARK: - 纸面交易风控设置（只约束手动单；R1 研究单保持固定规则）
struct RiskConfig {
    var maxLeverage: Double = 130
    var dailyLossLimit: Double = 500      // USDT；0 = 关闭
}
final class RiskStore {
    static let shared = RiskStore()
    private let d = UserDefaults.standard
    init() {
        d.removeObject(forKey: "nt.risk.maxConsecutiveLosses")
        d.removeObject(forKey: "nt.risk.cooldownMinutes")
    }
    var config: RiskConfig {
        RiskConfig(
            maxLeverage: d.object(forKey: "nt.risk.maxLeverage") as? Double ?? 130,
            dailyLossLimit: d.object(forKey: "nt.risk.dailyLossLimit") as? Double ?? 500
        )
    }
    func save(_ c: RiskConfig) {
        d.set(c.maxLeverage, forKey: "nt.risk.maxLeverage")
        d.set(c.dailyLossLimit, forKey: "nt.risk.dailyLossLimit")
        // 已移除连亏冷却期；清掉旧版本遗留的键
        d.removeObject(forKey: "nt.risk.maxConsecutiveLosses")
        d.removeObject(forKey: "nt.risk.cooldownMinutes")
    }
}

// MARK: - 纸面交易账户（只做模拟，不接 API key、不下单、不碰资金）
struct PaperPosition: Codable {
    var id: Int
    var symbol: String
    var side: String            // long / short
    var notional: Double        // 名义价值 USDT
    var qty: Double
    var entryPrice: Double
    var leverage: Double
    var openedAt: TimeInterval
    var source: String          // manual / R1
    var autoCloseAt: TimeInterval?
    var stopLoss: Double?
    var takeProfit: Double?
    var entryFee: Double
    var r1Key: String?
    var margin: Double { notional / max(1, leverage) }
}
struct PaperTrade: Codable {
    var id: Int
    var symbol: String
    var side: String
    var notional: Double
    var qty: Double
    var leverage: Double
    var entryPrice: Double
    var exitPrice: Double
    var openedAt: TimeInterval
    var closedAt: TimeInterval
    var pnl: Double
    var fee: Double
    var source: String
    var closeReason: String
    var r1Key: String?
    var stopLoss: Double? = nil
    /// 计入开仓手续费后的净盈亏（余额真实变化）
    var netPnL: Double { pnl - notional * 0.0005 }
    /// 仅在开仓时有止损价时可算 R 倍数；风险 = |entry - stop| × qty
    var rMultiple: Double? {
        guard let sl = stopLoss else { return nil }
        let risk = abs(entryPrice - sl) * qty
        guard risk > 1e-9 else { return nil }
        return netPnL / risk
    }
}
struct PaperState: Codable {
    var balance: Double = 10_000
    var positions: [PaperPosition] = []
    var trades: [PaperTrade] = []
    var nextID: Int = 1
    var r1Keys: [String] = []
}

final class PaperEngine {
    static let shared = PaperEngine()
    private(set) var state = PaperState()
    let feeRate = 0.0005
    private let dir: URL
    private let file: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        dir = base.appendingPathComponent("NotchTrade", isDirectory: true)
        file = dir.appendingPathComponent("paper.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
    }
    private func load() {
        guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(PaperState.self, from: data) else { return }
        state = s
    }
    private func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(state) { try? data.write(to: file, options: .atomic) }
    }
    var marginUsed: Double { state.positions.reduce(0) { $0 + $1.margin } }
    var available: Double { state.balance - marginUsed }
    func unrealized(_ p: PaperPosition, price: Double) -> Double {
        let dir = p.side == "long" ? 1.0 : -1.0
        return (price - p.entryPrice) * p.qty * dir
    }
    func equity(prices: [String: Double]) -> Double {
        state.balance + state.positions.reduce(0.0) { sum, p in
            let px = prices[p.symbol] ?? p.entryPrice
            return sum + unrealized(p, price: px)
        }
    }
    func hasR1Key(_ key: String) -> Bool { state.r1Keys.contains(key) }
    func hasOpenR1Position(_ key: String) -> Bool { state.positions.contains(where: { $0.r1Key == key }) }

    @discardableResult
    func open(symbol: String, side: String, notional: Double, leverage: Double, price: Double, source: String, stopLoss: Double?, takeProfit: Double?, autoCloseAt: TimeInterval?, r1Key: String?) -> (Bool, String) {
        guard price.isFinite, price > 0 else { return (false, "没有可用价格") }
        guard notional >= 5, notional.isFinite else { return (false, "名义金额至少 5 USDT") }
        guard leverage >= 1, leverage <= 130, leverage.isFinite else { return (false, "杠杆范围 1x–130x") }
        let risk = RiskStore.shared.config
        if leverage > risk.maxLeverage + 0.0001 {
            return (false, String(format: "风控：最大杠杆 %.0fx（可在复盘里调整）", risk.maxLeverage))
        }
        // 日亏损限额只约束手动单；R1 研究单继续按固定 20U 1x 记录，避免破坏前向样本。
        // 连亏冷却期已删除：连续亏损不会暂停手动单。
        if source != "R1" {
            let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
            let todayNet = state.trades.filter { $0.closedAt >= today }.reduce(0.0) { $0 + $1.netPnL }
            if risk.dailyLossLimit > 0, todayNet <= -risk.dailyLossLimit {
                return (false, String(format: "风控：今日已亏 %.2fU，达到限额 %.0fU，明天再交易", -todayNet, risk.dailyLossLimit))
            }
        }
        if let key = r1Key, hasR1Key(key) { return (false, "这个 R1 信号已经开过纸面仓") }
        let margin = notional / leverage
        let fee = notional * feeRate
        guard available >= margin + fee else { return (false, String(format: "可用余额不足（需保证金 %.2f + 手续费 %.2f）", margin, fee)) }
        if let sl = stopLoss {
            if !sl.isFinite || sl <= 0 { return (false, "止损价无效") }
            if side == "long" && sl >= price { return (false, "做多的止损价必须低于开仓价") }
            if side == "short" && sl <= price { return (false, "做空的止损价必须高于开仓价") }
        }
        if let tp = takeProfit {
            if !tp.isFinite || tp <= 0 { return (false, "止盈价无效") }
            if side == "long" && tp <= price { return (false, "做多的止盈价必须高于开仓价") }
            if side == "short" && tp >= price { return (false, "做空的止盈价必须低于开仓价") }
        }
        let id = state.nextID; state.nextID += 1
        let pos = PaperPosition(id: id, symbol: symbol, side: side, notional: notional, qty: notional / price, entryPrice: price, leverage: leverage, openedAt: Date().timeIntervalSince1970, source: source, autoCloseAt: autoCloseAt, stopLoss: stopLoss, takeProfit: takeProfit, entryFee: fee, r1Key: r1Key)
        state.balance -= fee
        state.positions.append(pos)
        if let key = r1Key {
            state.r1Keys.append(key)
            if state.r1Keys.count > 300 { state.r1Keys.removeFirst(state.r1Keys.count - 300) }
            R1LedgerStore.shared.recordPaperOpen(r1Key: key, symbol: symbol, price: price, tradeID: id, openedAt: pos.openedAt)
        }
        save()
        return (true, String(format: "已纸面开%@ %@ %.0fU %gx @ %@", side == "long" ? "多" : "空", NAMES[symbol] ?? symbol, notional, leverage, fmtPrice(price)))
    }

    @discardableResult
    func close(id: Int, price: Double, reason: String) -> PaperTrade? {
        guard let idx = state.positions.firstIndex(where: { $0.id == id }), price.isFinite, price > 0 else { return nil }
        let p = state.positions.remove(at: idx)
        let exitFee = p.notional * feeRate
        let dir = p.side == "long" ? 1.0 : -1.0
        let pnl = (price - p.entryPrice) * p.qty * dir - exitFee
        state.balance += pnl
        let now = Date().timeIntervalSince1970
        let t = PaperTrade(id: p.id, symbol: p.symbol, side: p.side, notional: p.notional, qty: p.qty, leverage: p.leverage, entryPrice: p.entryPrice, exitPrice: price, openedAt: p.openedAt, closedAt: now, pnl: pnl, fee: p.entryFee + exitFee, source: p.source, closeReason: reason, r1Key: p.r1Key, stopLoss: p.stopLoss)
        state.trades.append(t)
        if t.source == "R1", let key = t.r1Key {
            R1LedgerStore.shared.recordPaperClose(trade: t, r1Key: key)
        }
        save()
        return t
    }

    /// 每轮行情 tick 调用：R1 120 分钟到期、止损、止盈。返回是否有平仓。
    @discardableResult
    func tick(prices: [String: Double], now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        var closed = false
        for p in state.positions {
            guard let px = prices[p.symbol], px > 0 else { continue }
            var reason: String?
            var closePx = px
            // 高杠杆强平：亏损达到保证金（1x 时价格跌到 0 才触发）
            if p.leverage > 1 {
                let liq = p.side == "long" ? p.entryPrice * (1 - 1 / p.leverage) : p.entryPrice * (1 + 1 / p.leverage)
                if p.side == "long", px <= liq { reason = "强平（保证金耗尽）"; closePx = max(0, liq) }
                if p.side == "short", px >= liq { reason = "强平（保证金耗尽）"; closePx = liq }
            }
            if reason == nil, let ac = p.autoCloseAt, now >= ac { reason = "R1 120min 到期" }
            else if reason == nil, let sl = p.stopLoss {
                if p.side == "long", px <= sl { reason = "止损" }
                if p.side == "short", px >= sl { reason = "止损" }
            }
            if reason == nil, let tp = p.takeProfit {
                if p.side == "long", px >= tp { reason = "止盈" }
                if p.side == "short", px <= tp { reason = "止盈" }
            }
            if let r = reason {
                _ = close(id: p.id, price: closePx, reason: r)
                closed = true
            }
        }
        return closed
    }

    /// 已平仓净值曲线 + 当前实时净值（含浮动盈亏）。从 10,000 起始。
    func equitySeries(prices: [String: Double]) -> [(Double, Double)] {
        let now = Date().timeIntervalSince1970
        let sorted = state.trades.sorted { $0.closedAt < $1.closedAt }
        var pts: [(Double, Double)] = []
        var eq = 10_000.0
        if let first = sorted.first {
            pts.append((first.openedAt, eq))
            for t in sorted { eq += t.netPnL; pts.append((t.closedAt, eq)) }
        } else {
            pts.append((now - 3600, eq))
        }
        let live = equity(prices: prices)
        if pts.last?.1 != live || state.positions.isEmpty == false {
            pts.append((now, live))
        }
        return pts
    }

    func reset() {
        state = PaperState()
        state.nextID = 1
        R1LedgerStore.shared.clearPaperFields()
        state.r1Keys = []
        save()
    }
}
// MARK: - 缠论 + SMC 分析
struct CPen { let startTs: Int; let endTs: Int; let startPrice: Double; let endPrice: Double; let isUp: Bool }
struct CZhongshu { let low: Double; let high: Double; let startTs: Int; let endTs: Int }
struct CSegment { let startTs: Int; let endTs: Int; let startPrice: Double; let endPrice: Double; let isUp: Bool; let pens: Int }
struct SMCZoneLite { let kind: String; let low: Double; let high: Double; let startTs: Int; let mitigated: Bool }
struct TradeAnalysis {
    let pens: [CPen]
    let zhongshu: CZhongshu?
    let segment: CSegment?
    let trend: String
    let divergence: String
    let buyPoint: String
    let obZones: [SMCZoneLite]
    let fvgZones: [SMCZoneLite]
    static let empty = TradeAnalysis(pens: [], zhongshu: nil, segment: nil, trend: "—", divergence: "—", buyPoint: "—", obZones: [], fvgZones: [])
}

enum ChanLite {
    static func analyze(_ bars: [KBar]) -> TradeAnalysis {
        guard bars.count > 30 else { return .empty }
        // 包含处理
        var merged: [KBar] = []
        var dir = 1
        for k in bars {
            guard var last = merged.last else { merged.append(k); continue }
            let include = (k.high <= last.high && k.low >= last.low) || (k.high >= last.high && k.low <= last.low)
            if include {
                let high = dir > 0 ? max(k.high, last.high) : min(k.high, last.high)
                let low = dir > 0 ? max(k.low, last.low) : min(k.low, last.low)
                last.high = high; last.low = low; last.close = k.close; last.ts = k.ts
                merged[merged.count - 1] = last
            } else {
                dir = k.high > last.high ? 1 : -1
                merged.append(k)
            }
        }
        // 分型
        struct F { let idx: Int; let ts: Int; let price: Double; let isTop: Bool }
        var fs: [F] = []
        if merged.count >= 3 {
            for i in 1..<(merged.count - 1) {
                let a = merged[i - 1], b = merged[i], c = merged[i + 1]
                if b.high > a.high && b.high > c.high && b.low > a.low && b.low > c.low { fs.append(F(idx: i, ts: b.ts, price: b.high, isTop: true)) }
                else if b.low < a.low && b.low < c.low && b.high < a.high && b.high < c.high { fs.append(F(idx: i, ts: b.ts, price: b.low, isTop: false)) }
            }
        }
        var pens: [CPen] = []
        var last: F?
        for f in fs {
            guard let l = last else { last = f; continue }
            if f.isTop == l.isTop {
                if (f.isTop && f.price > l.price) || (!f.isTop && f.price < l.price) { last = f }
                continue
            }
            if abs(f.idx - l.idx) >= 4 {
                if (l.isTop && f.price < l.price) || (!l.isTop && f.price > l.price) {
                    pens.append(CPen(startTs: l.ts, endTs: f.ts, startPrice: l.price, endPrice: f.price, isUp: !l.isTop))
                    last = f
                }
            }
        }
        // 中枢
        var zs: CZhongshu?
        if pens.count >= 3 {
            for i in 0...(pens.count - 3) {
                let trio = pens[i..<(i + 3)]
                let low = trio.map { min($0.startPrice, $0.endPrice) }.max() ?? 0
                let high = trio.map { max($0.startPrice, $0.endPrice) }.min() ?? 0
                if low < high { zs = CZhongshu(low: low, high: high, startTs: pens[i].startTs, endTs: pens[i + 2].endTs) }
            }
        }
        // 简化线段
        var seg: CSegment?
        for k in [3, 5, 7] where pens.count >= k {
            let group = Array(pens.suffix(k))
            guard let first = group.first, let last = group.last, first.isUp == last.isUp else { continue }
            let first3 = Array(group.prefix(3))
            let low = first3.map { min($0.startPrice, $0.endPrice) }.max() ?? 0
            let high = first3.map { max($0.startPrice, $0.endPrice) }.min() ?? 0
            if low < high {
                seg = CSegment(startTs: first.startTs, endTs: last.endTs, startPrice: first.startPrice, endPrice: last.endPrice, isUp: first.isUp, pens: k)
                break
            }
        }
        // MACD 背驰
        func ema(_ vals: [Double], _ n: Int) -> [Double] {
            var out: [Double] = []; let k = 2.0 / Double(n + 1); var prev = vals[0]
            for (i, v) in vals.enumerated() { prev = i == 0 ? v : v * k + prev * (1 - k); out.append(prev) }
            return out
        }
        let closes = bars.map { $0.close }
        let e12 = ema(closes, 12), e26 = ema(closes, 26)
        let dif = zip(e12, e26).map { $0 - $1 }
        let dea = ema(dif, 9)
        let hist = zip(dif, dea).map { ($0 - $1) * 2 }
        func area(_ p: CPen) -> Double {
            guard let si = bars.firstIndex(where: { $0.ts == p.startTs }), let ei = bars.firstIndex(where: { $0.ts == p.endTs }), si < ei else { return 0 }
            var s = 0.0
            for i in si...ei where i < hist.count { s += abs(hist[i]) }
            return s
        }
        let downPens = pens.filter { !$0.isUp }, upPens = pens.filter { $0.isUp }
        var divergence = "—"
        if downPens.count >= 2 {
            let a = downPens[downPens.count - 2], b = downPens[downPens.count - 1]
            if b.endPrice <= a.endPrice && area(b) < area(a) * 0.9 { divergence = "底背驰" }
        }
        if divergence == "—", upPens.count >= 2 {
            let a = upPens[upPens.count - 2], b = upPens[upPens.count - 1]
            if b.endPrice >= a.endPrice && area(b) < area(a) * 0.9 { divergence = "顶背驰" }
        }
        // 买卖点
        var buyPoint = "—"
        if let z = zs, let lastBar = bars.last, lastBar.close > z.high, let lp = pens.last, !lp.isUp, lp.endPrice > z.high { buyPoint = "三买候选" }
        else if divergence == "底背驰", pens.last?.isUp == false { buyPoint = "一买候选" }
        else if downPens.count >= 2, pens.last?.isUp == false {
            let a = downPens[downPens.count - 2], b = downPens[downPens.count - 1]
            if b.endPrice > a.endPrice { buyPoint = "二买候选" }
        }
        let trend: String
        if let lp = pens.last, let prev = pens.dropLast().last {
            if lp.isUp && lp.endPrice > prev.endPrice { trend = "向上笔" }
            else if !lp.isUp && lp.endPrice < prev.endPrice { trend = "向下笔" }
            else { trend = "盘整" }
        } else { trend = "—" }
        // ATR
        var tr = [Double](repeating: 0, count: bars.count)
        for i in bars.indices {
            if i == 0 { tr[i] = bars[i].high - bars[i].low }
            else {
                let pc = bars[i - 1].close
                tr[i] = max(bars[i].high - bars[i].low, max(abs(bars[i].high - pc), abs(bars[i].low - pc)))
            }
        }
        var atr = [Double](repeating: 0, count: bars.count)
        var sum = 0.0
        for i in bars.indices {
            sum += tr[i]
            if i >= 14 { sum -= tr[i - 14] }
            atr[i] = sum / Double(min(i + 1, 14))
        }
        // FVG
        var lastBullFVG: SMCZoneLite?, lastBearFVG: SMCZoneLite?
        var lastBullFVGAny: SMCZoneLite?, lastBearFVGAny: SMCZoneLite?
        if bars.count > 2 {
            for i in max(2, bars.count - 160)..<bars.count {
                let a = bars[i - 2], c = bars[i]
                if c.low > a.high, c.low - a.high > atr[i] * 0.18 {
                    let mit = i + 1 < bars.count && bars[(i + 1)...].contains { $0.low <= a.high }
                    let z = SMCZoneLite(kind: "bullFVG", low: a.high, high: c.low, startTs: a.ts, mitigated: mit)
                    lastBullFVGAny = z; if !mit { lastBullFVG = z }
                } else if c.high < a.low, a.low - c.high > atr[i] * 0.18 {
                    let mit = i + 1 < bars.count && bars[(i + 1)...].contains { $0.high >= a.low }
                    let z = SMCZoneLite(kind: "bearFVG", low: c.high, high: a.low, startTs: a.ts, mitigated: mit)
                    lastBearFVGAny = z; if !mit { lastBearFVG = z }
                }
            }
        }
        let fvgs = [lastBullFVG ?? lastBullFVGAny, lastBearFVG ?? lastBearFVGAny].compactMap { $0 }
        // OB
        var lastBullOB: SMCZoneLite?, lastBearOB: SMCZoneLite?
        var lastBullOBAny: SMCZoneLite?, lastBearOBAny: SMCZoneLite?
        var swingHigh: (idx: Int, price: Double)?
        var swingLow: (idx: Int, price: Double)?
        for i in 3..<bars.count {
            let p = i - 2
            if bars[p].high > bars[p - 1].high && bars[p].high > bars[p + 1].high { swingHigh = (p, bars[p].high) }
            if bars[p].low < bars[p - 1].low && bars[p].low < bars[p + 1].low { swingLow = (p, bars[p].low) }
            if let sh = swingHigh, i > sh.idx + 1, bars[i].close > sh.price {
                if let oi = (sh.idx..<i).reversed().first(where: { bars[$0].close < bars[$0].open }) {
                    let lo = bars[oi].low, hi = bars[oi].high
                    let mit = i + 1 < bars.count && bars[(i + 1)...].contains { $0.low <= lo }
                    let z = SMCZoneLite(kind: "bullOB", low: lo, high: hi, startTs: bars[oi].ts, mitigated: mit)
                    lastBullOBAny = z; if !mit { lastBullOB = z }
                }
                swingHigh = nil
            }
            if let sl = swingLow, i > sl.idx + 1, bars[i].close < sl.price {
                if let oi = (sl.idx..<i).reversed().first(where: { bars[$0].close > bars[$0].open }) {
                    let lo = bars[oi].low, hi = bars[oi].high
                    let mit = i + 1 < bars.count && bars[(i + 1)...].contains { $0.high >= hi }
                    let z = SMCZoneLite(kind: "bearOB", low: lo, high: hi, startTs: bars[oi].ts, mitigated: mit)
                    lastBearOBAny = z; if !mit { lastBearOB = z }
                }
                swingLow = nil
            }
        }
        let obs = [lastBullOB ?? lastBullOBAny, lastBearOB ?? lastBearOBAny].compactMap { $0 }
        return TradeAnalysis(pens: pens, zhongshu: zs, segment: seg, trend: trend, divergence: divergence, buyPoint: buyPoint, obZones: obs, fvgZones: fvgs)
    }
}


// MARK: - 图表
enum ChartDrawTool { case none, horizontal, trend }
struct ChartDrawing {
    let kind: String   // hline / trend
    let price1: Double
    let price2: Double
    let ts1: Int
    let ts2: Int
}

// MARK: - 指标计算（RSI / MACD / 潮汐 Tide）
enum NotchIndicator {
    static func ema(_ v: [Double], _ n: Int) -> [Double] {
        guard !v.isEmpty else { return [] }
        let k = 2.0 / Double(n + 1)
        var out = [Double](repeating: v[0], count: v.count)
        for i in 1..<v.count { out[i] = v[i] * k + out[i - 1] * (1 - k) }
        return out
    }
    static func rsi(_ bars: [KBar], _ n: Int = 14) -> [Double] {
        guard bars.count > n else { return [] }
        var out = [Double](repeating: 50, count: bars.count)
        var gain = 0.0, loss = 0.0
        for i in 1...n {
            let d = bars[i].close - bars[i - 1].close
            if d > 0 { gain += d } else { loss -= d }
        }
        var ag = gain / Double(n), al = loss / Double(n)
        out[n] = al == 0 ? 100 : 100 - 100 / (1 + ag / al)
        for i in (n + 1)..<bars.count {
            let d = bars[i].close - bars[i - 1].close
            ag = (ag * Double(n - 1) + max(0, d)) / Double(n)
            al = (al * Double(n - 1) + max(0, -d)) / Double(n)
            out[i] = al == 0 ? 100 : 100 - 100 / (1 + ag / al)
        }
        return out
    }
    static func macd(_ bars: [KBar]) -> (dif: [Double], dea: [Double], hist: [Double]) {
        let closes = bars.map { $0.close }
        guard closes.count > 26 else { return ([], [], []) }
        let e12 = ema(closes, 12), e26 = ema(closes, 26)
        let dif = zip(e12, e26).map { $0 - $1 }
        let dea = ema(dif, 9)
        let hist = zip(dif, dea).map { ($0 - $1) * 2 }
        return (dif, dea, hist)
    }
    static func atr(_ bars: [KBar], _ n: Int = 14) -> [Double] {
        guard bars.count > n else { return [] }
        var tr = [Double](repeating: 0, count: bars.count)
        for i in bars.indices {
            if i == 0 { tr[i] = bars[i].high - bars[i].low }
            else {
                let pc = bars[i - 1].close
                tr[i] = max(bars[i].high - bars[i].low, max(abs(bars[i].high - pc), abs(bars[i].low - pc)))
            }
        }
        var out = [Double](repeating: 0, count: bars.count)
        var a = tr[1...n].reduce(0, +) / Double(n)
        out[n] = a
        for i in (n + 1)..<bars.count { a = (a * Double(n - 1) + tr[i]) / Double(n); out[i] = a }
        for i in 0..<n { out[i] = out[n] }
        return out
    }
    /// 潮汐 Tide：趋势 / RSI 动量 / MACD 动能 / 量能 的合成强度（0–100，实验指标）
    static func tide(_ bars: [KBar]) -> (score: Double, label: String, rsi: Double, dif: Double, dea: Double, hist: Double, atr: Double)? {
        guard bars.count > 30, let last = bars.last else { return nil }
        let closes = bars.map { $0.close }
        let e9 = ema(closes, 9), e21 = ema(closes, 21)
        let r = rsi(bars, 14); let m = macd(bars); let a = atr(bars, 14)
        guard let rsiV = r.last, let atrV = a.last, let dif = m.dif.last, let dea = m.dea.last, let hist = m.hist.last, let e9v = e9.last, let e21v = e21.last else { return nil }
        let unit = max(atrV, last.close * 0.0005, 1e-9)
        let trend = max(-2, min(2, (e9v - e21v) / unit)) * 14
        let momentum = (rsiV - 50) / 50 * 22
        let macdV = max(-1.5, min(1.5, hist / (unit * 0.5))) * 16
        let recentVol = bars.suffix(20).map { $0.volume }
        let avgVol = max(1e-9, recentVol.reduce(0, +) / Double(max(1, recentVol.count)))
        let volV = max(-1, min(2, last.volume / avgVol - 1)) * 6
        let score = max(0, min(100, 50 + trend + momentum + macdV + volV))
        let label = score >= 62 ? "偏多" : (score <= 38 ? "偏空" : "震荡")
        return (score, label, rsiV, dif, dea, hist, atrV)
    }
}

// MARK: - 裸K价格行为（结构点 HH/HL/LH/LL、BOS/CHoCH、最近支撑阻力）
struct PASwing { let index: Int; let price: Double; let isHigh: Bool; let label: String }
struct PABreak { let index: Int; let price: Double; let isUp: Bool; let kind: String; let level: Double }
struct PAResult {
    let swings: [PASwing]
    let breaks: [PABreak]
    let trend: String
    let support: Double?
    let resistance: Double?
}
enum PriceAction {
    static func analyze(_ bars: [KBar], lookback: Int = 2) -> PAResult {
        guard bars.count > lookback * 2 + 4 else { return PAResult(swings: [], breaks: [], trend: "震荡", support: nil, resistance: nil) }
        // 1) 候选分型：左右各 lookback 根
        var cands: [(i: Int, p: Double, high: Bool)] = []
        for i in lookback..<(bars.count - lookback) {
            var isH = true, isL = true
            for k in 1...lookback {
                if bars[i].high <= bars[i - k].high || bars[i].high <= bars[i + k].high { isH = false }
                if bars[i].low >= bars[i - k].low || bars[i].low >= bars[i + k].low { isL = false }
            }
            if isH && isL { if bars[i].close >= bars[i].open { isL = false } else { isH = false } }
            if isH { cands.append((i, bars[i].high, true)) }
            if isL { cands.append((i, bars[i].low, false)) }
        }
        // 2) 只保留交替的高低点；同向保留更极端的那个
        var pivots: [(i: Int, p: Double, high: Bool)] = []
        for c in cands.sorted(by: { $0.i < $1.i }) {
            if let last = pivots.last, last.high == c.high {
                if c.high && c.p > last.p { pivots[pivots.count - 1] = c }
                else if !c.high && c.p < last.p { pivots[pivots.count - 1] = c }
                continue
            }
            pivots.append(c)
        }
        // 3) 结构标签：HH / LH / HL / LL（相等标 EQH / EQL）
        var prevH: Double?, prevL: Double?
        var swings: [PASwing] = []
        for p in pivots {
            let label: String
            if p.high {
                if let ph = prevH { label = p.p > ph ? "HH" : (p.p < ph ? "LH" : "EQH") } else { label = "H" }
                prevH = p.p
            } else {
                if let pl = prevL { label = p.p > pl ? "HL" : (p.p < pl ? "LL" : "EQL") } else { label = "L" }
                prevL = p.p
            }
            swings.append(PASwing(index: p.i, price: p.p, isHigh: p.high, label: label))
        }
        // 4) 用收盘价突破最近摆动高低点：BOS / CHoCH
        var lastH: (price: Double, index: Int)?
        var lastL: (price: Double, index: Int)?
        var hiBroken = false, loBroken = false
        var trend = 0
        var breaks: [PABreak] = []
        var pi = 0
        let startJ = min(bars.count - 1, lookback * 2)
        for j in startJ..<bars.count {
            while pi < pivots.count, pivots[pi].i <= j - lookback {
                let p = pivots[pi]
                if p.high { lastH = (p.p, p.i); hiBroken = false } else { lastL = (p.p, p.i); loBroken = false }
                pi += 1
            }
            if let h = lastH, !hiBroken, bars[j].close > h.price {
                let kind = trend < 0 ? "CHoCH" : "BOS"
                breaks.append(PABreak(index: j, price: bars[j].high, isUp: true, kind: kind, level: h.price))
                trend = 1; hiBroken = true
            }
            if let l = lastL, !loBroken, bars[j].close < l.price {
                let kind = trend > 0 ? "CHoCH" : "BOS"
                breaks.append(PABreak(index: j, price: bars[j].low, isUp: false, kind: kind, level: l.price))
                trend = -1; loBroken = true
            }
        }
        let support = pivots.last(where: { !$0.high })?.p
        let resistance = pivots.last(where: { $0.high })?.p
        let trendText = trend > 0 ? "多头" : (trend < 0 ? "空头" : "震荡")
        return PAResult(swings: swings, breaks: breaks, trend: trendText, support: support, resistance: resistance)
    }
}

final class TradeChartView: NSView {
    var bars: [KBar] = [] { didSet { clampPan(); needsDisplay = true } }
    var analysis: TradeAnalysis = .empty { didSet { needsDisplay = true } }
    var symbol = "BTCUSDT" { didSet { needsDisplay = true } }
    var interval = "15m"
    var showMA = true, showBOLL = false, showChan = true, showSMC = true
    var showRSI = false
    var showMACD = false
    var showTide = true
    var showPA = true
    var showOB = true
    var showATR = false
    var paneTitle = "" { didSet { needsDisplay = true } }
    var isActive = true { didSet { needsDisplay = true } }
    var showsPaneTitle = false { didSet { needsDisplay = true } }
    var showsActiveBorder = false { didSet { needsDisplay = true } }
    var onActivate: (() -> Void)?
    var onHoverTs: ((Int?) -> Void)?
    var linkedHoverTs: Int?
    var drawTool: ChartDrawTool = .none { didSet { pendingTrend = nil; needsDisplay = true } }
    var drawings: [ChartDrawing] = []
    var pendingTrend: (price: Double, ts: Int)?
    var onDrawingFinished: (() -> Void)?
    private(set) var visibleCount = 120
    private var panBars = 0
    private var lastDragX: CGFloat = 0
    private var hover: NSPoint?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func resetZoom() { visibleCount = 120; panBars = 0; needsDisplay = true }
    func zoomIn() { visibleCount = max(24, Int(Double(visibleCount) * 0.75)); clampPan(); needsDisplay = true }
    func zoomOut() { visibleCount = min(300, max(24, Int(Double(visibleCount) * 1.33))); clampPan(); needsDisplay = true }
    private func clampPan() {
        let c = max(24, min(bars.count, visibleCount))
        panBars = max(0, min(max(0, bars.count - c), panBars))
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t); tracking = t
    }
    override func mouseMoved(with event: NSEvent) {
        hover = convert(event.locationInWindow, from: nil); needsDisplay = true
        onHoverTs?(hover.flatMap { hoverTimestamp($0) })
    }
    override func mouseExited(with event: NSEvent) {
        hover = nil; needsDisplay = true
        onHoverTs?(nil)
    }
    private func hoverTimestamp(_ hp: NSPoint) -> Int? {
        guard bars.count > 3 else { return nil }
        let w = bounds.width, h = bounds.height
        let L = chartLayout(w, h)
        let padL = L.padL, padR = L.padR
        guard hp.x >= padL, hp.x <= w - padR, hp.y >= L.priceBottom, hp.y <= L.priceTop else { return nil }
        clampPan()
        let count = max(24, min(bars.count, visibleCount))
        let end = bars.count - panBars
        let start = max(0, end - count)
        let vis = Array(bars[start..<end])
        guard vis.count > 1 else { return nil }
        let step = (w - padL - padR) / CGFloat(max(1, vis.count - 1))
        let idx = max(0, min(vis.count - 1, Int((hp.x - padL) / max(1, step))))
        return vis[idx].ts
    }
    private struct ChartLayout {
        let padL: CGFloat, padR: CGFloat, padT: CGFloat, padB: CGFloat
        let volH: CGFloat, gap: CGFloat
        let volBottom: CGFloat, volTop: CGFloat
        let rsiBottom: CGFloat, rsiTop: CGFloat
        let macdBottom: CGFloat, macdTop: CGFloat
        let atrBottom: CGFloat, atrTop: CGFloat
        let priceBottom: CGFloat, priceTop: CGFloat, priceH: CGFloat
    }
    private func chartLayout(_ w: CGFloat, _ h: CGFloat) -> ChartLayout {
        let padL: CGFloat = 10, padR: CGFloat = 62, padT: CGFloat = 12, padB: CGFloat = 22
        let compact = h < 360
        let volH: CGFloat = compact ? 40 : 68
        let gap: CGFloat = compact ? 8 : 12
        let rsiH: CGFloat = compact ? 32 : 54
        let macdH: CGFloat = compact ? 36 : 60
        let atrH: CGFloat = compact ? 26 : 40
        let subGap: CGFloat = compact ? 7 : 10
        let volBottom = padB, volTop = padB + volH
        var cursor = volTop
        var rsiBottom: CGFloat = 0, rsiTop: CGFloat = 0, macdBottom: CGFloat = 0, macdTop: CGFloat = 0, atrBottom: CGFloat = 0, atrTop: CGFloat = 0
        if showRSI { rsiBottom = cursor + subGap; rsiTop = rsiBottom + rsiH; cursor = rsiTop }
        if showMACD { macdBottom = cursor + subGap; macdTop = macdBottom + macdH; cursor = macdTop }
        if showATR { atrBottom = cursor + subGap; atrTop = atrBottom + atrH; cursor = atrTop }
        let priceBottom = (showRSI || showMACD || showATR) ? cursor + subGap : volTop + gap
        let priceTop = h - padT
        let priceH = max(28, priceTop - priceBottom)
        return ChartLayout(padL: padL, padR: padR, padT: padT, padB: padB, volH: volH, gap: gap, volBottom: volBottom, volTop: volTop, rsiBottom: rsiBottom, rsiTop: rsiTop, macdBottom: macdBottom, macdTop: macdTop, atrBottom: atrBottom, atrTop: atrTop, priceBottom: priceBottom, priceTop: priceTop, priceH: priceH)
    }

    private func drawingPoint(_ event: NSEvent) -> (price: Double, ts: Int)? {
        guard bars.count > 3 else { return nil }
        let loc = convert(event.locationInWindow, from: nil)
        let w = bounds.width, h = bounds.height
        let L = chartLayout(w, h)
        let padL = L.padL, padR = L.padR
        let count = max(24, min(bars.count, visibleCount))
        clampPan()
        let end = bars.count - panBars
        let start = max(0, end - count)
        let vis = Array(bars[start..<end])
        guard vis.count > 2, let lo = vis.map({ $0.low }).min(), let hi = vis.map({ $0.high }).max(), hi > lo else { return nil }
        let padRange = max((hi - lo) * 0.06, 0.0001)
        let lo2 = lo - padRange, hi2 = hi + padRange
        let priceH = L.priceH
        let priceBottom = L.priceBottom
        let priceTop = L.priceTop
        let secs = max(1.0, Double(bars[1].ts - bars[0].ts))
        let step = (w - padL - padR) / CGFloat(max(1, vis.count - 1))
        let x = max(padL, min(w - padR, loc.x))
        let py = max(priceBottom, min(priceTop, loc.y))
        let price = lo2 + Double((py - priceBottom) / max(1, priceH)) * (hi2 - lo2)
        let ts = vis.first!.ts + Int(round(Double((x - padL) / max(1, step)) * secs))
        return (price, ts)
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onActivate?()
        if drawTool != .none {
            guard let pt = drawingPoint(event) else { return }
            switch drawTool {
            case .horizontal:
                drawings.append(ChartDrawing(kind: "hline", price1: pt.price, price2: pt.price, ts1: pt.ts, ts2: pt.ts))
                drawTool = .none
                onDrawingFinished?()
            case .trend:
                if let first = pendingTrend {
                    drawings.append(ChartDrawing(kind: "trend", price1: first.price, price2: pt.price, ts1: first.ts, ts2: pt.ts))
                    pendingTrend = nil
                    drawTool = .none
                    onDrawingFinished?()
                } else {
                    pendingTrend = pt
                }
            default:
                break
            }
            needsDisplay = true
            return
        }
        if event.clickCount == 2 { resetZoom(); return }
        lastDragX = event.locationInWindow.x
    }
    override func mouseDragged(with event: NSEvent) {
        if drawTool != .none { return }
        let dx = event.locationInWindow.x - lastDragX
        lastDragX = event.locationInWindow.x
        let step = (bounds.width - 80) / CGFloat(max(1, max(24, min(bars.count, visibleCount)) - 1))
        panBars += Int(-dx / max(1, step))
        clampPan(); needsDisplay = true
    }
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > 0.01 {
            let f = event.scrollingDeltaY > 0 ? 0.86 : 1.16
            visibleCount = max(24, min(300, Int(Double(visibleCount) * f)))
            clampPan(); needsDisplay = true
        }
    }
    override func magnify(with event: NSEvent) {
        let f = max(0.4, 1 - Double(event.magnification))
        visibleCount = max(24, min(300, Int(Double(visibleCount) * f)))
        clampPan(); needsDisplay = true
    }

    private func label(_ text: String, at p: NSPoint, color: NSColor, font: NSFont = NSFont.systemFont(ofSize: 9, weight: .semibold)) {
        guard !text.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let sz = (text as NSString).size(withAttributes: attrs)
        let rect = NSRect(x: p.x - 2, y: p.y - 1, width: sz.width + 4, height: sz.height + 2)
        NSColor(calibratedWhite: 0.03, alpha: 0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5).fill()
        (text as NSString).draw(at: p, withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let w = bounds.width, h = bounds.height
        BG.setFill(); NSBezierPath(rect: bounds).fill()
        guard bars.count > 3 else {
            let s = "加载行情中…" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: MUTED]
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: (w - sz.width) / 2, y: (h + sz.height) / 2), withAttributes: attrs)
            return
        }
        let L = chartLayout(w, h)
        let padL = L.padL, padR = L.padR, padT = L.padT, padB = L.padB
        let volH = L.volH, gap = L.gap
        let count = max(24, min(bars.count, visibleCount))
        clampPan()
        let end = bars.count - panBars
        let start = max(0, end - count)
        let vis = Array(bars[start..<end])
        guard vis.count > 2 else { return }
        let secs = max(1.0, Double(bars[1].ts - bars[0].ts))
        let priceH = L.priceH
        let priceTop = L.priceTop
        let priceBottom = L.priceBottom
        let volTop = L.volTop, volBottom = L.volBottom
        let plotW = w - padL - padR
        let step = plotW / CGFloat(max(1, vis.count - 1))

        // 价格范围（只用可见 K 线，便于画线价格↔像素一致；出界 SMC 框会被裁剪）
        var lo = vis.map { $0.low }.min() ?? 0
        var hi = vis.map { $0.high }.max() ?? 1
        let padRange = max((hi - lo) * 0.06, 0.0001)
        lo -= padRange; hi += padRange
        func y(_ p: Double) -> CGFloat { priceBottom + CGFloat((p - lo) / (hi - lo)) * priceH }
        func x(_ ts: Int) -> CGFloat { padL + max(0, min(CGFloat(vis.count - 1), CGFloat(Double(ts - vis.first!.ts) / secs))) * step }
        let maxVol = max(1, vis.map { $0.volume }.max() ?? 1)
        func vy(_ v: Double) -> CGFloat { volBottom + CGFloat(v / maxVol) * volH }
        let tideVal = showTide ? NotchIndicator.tide(bars) : nil
        let pa = showPA ? PriceAction.analyze(bars) : nil
        let obAux = (showOB && symbol == "BTCUSDT") ? OrderbookAuxStore.shared.latest : nil

        // 潮汐背景微光（实验指标，只做低对比提示）
        if let tv = tideVal {
            let col = tv.score >= 62 ? UP : (tv.score <= 38 ? DOWN : NSColor.clear)
            if !col.isEqual(NSColor.clear) {
                col.withAlphaComponent(0.045).setFill()
                NSBezierPath(rect: NSRect(x: padL, y: priceBottom, width: plotW, height: priceH)).fill()
            }
        }

        // 网格 + 价格轴
        for i in 0...4 {
            let yy = priceBottom + priceH * CGFloat(i) / 4
            GRID.setStroke(); let p = NSBezierPath(); p.move(to: NSPoint(x: padL, y: yy)); p.line(to: NSPoint(x: w - padR, y: yy)); p.stroke()
            let pv = lo + (hi - lo) * Double(i) / 4
            let s = fmtPrice(pv) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular), .foregroundColor: MUTED]
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: w - padR + 6, y: yy - sz.height / 2), withAttributes: attrs)
        }
        // 时间轴
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "zh_CN")
        timeFmt.dateFormat = (interval == "1d" || interval == "4h") ? "MM-dd" : "MM-dd HH:mm"
        for k in 0...4 {
            let idx = Int(CGFloat(vis.count - 1) * CGFloat(k) / 4)
            let xp = padL + CGFloat(idx) * step
            let s = timeFmt.string(from: Date(timeIntervalSince1970: TimeInterval(vis[idx].ts))) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular), .foregroundColor: MUTED]
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: min(w - padR - sz.width, max(padL, xp - sz.width / 2)), y: 5), withAttributes: attrs)
        }

        // SMC 区域（先画，在 K 线后面）
        if showSMC {
            for z in analysis.obZones + analysis.fvgZones {
                guard z.startTs <= vis.last!.ts else { continue }
                let x1 = x(z.startTs), x2 = padL + CGFloat(vis.count - 1) * step
                let rect = NSRect(x: x1, y: y(z.low), width: max(8, x2 - x1), height: max(2, y(z.high) - y(z.low)))
                let bull = z.kind.hasPrefix("bull"); let fvg = z.kind.hasSuffix("FVG")
                let col = bull ? UP : DOWN
                col.withAlphaComponent(fvg ? 0.08 : 0.13).setFill(); NSBezierPath(rect: rect).fill()
                col.withAlphaComponent(fvg ? 0.50 : 0.68).setStroke()
                let bp = NSBezierPath(rect: rect); bp.lineWidth = fvg ? 0.8 : 1.0
                if fvg { bp.setLineDash([3, 2], count: 2, phase: 0) }
                bp.stroke()
            }
        }
        // 成交量
        let bodyW = max(1.6, min(11, step * 0.62))
        for (i, b) in vis.enumerated() {
            let cx = padL + CGFloat(i) * step
            let up = b.close >= b.open
            (up ? UP : DOWN).withAlphaComponent(0.32).setFill()
            NSBezierPath(rect: NSRect(x: cx - bodyW / 2, y: volBottom, width: bodyW, height: max(1, vy(b.volume) - volBottom))).fill()
            // K 线
            (up ? UP : DOWN).withAlphaComponent(0.92).setStroke()
            let wick = NSBezierPath(); wick.move(to: NSPoint(x: cx, y: y(b.high))); wick.line(to: NSPoint(x: cx, y: y(b.low))); wick.lineWidth = 1.0; wick.stroke()
            let top = max(y(b.open), y(b.close)), bot = min(y(b.open), y(b.close))
            (up ? UP : DOWN).setFill()
            NSBezierPath(rect: NSRect(x: cx - bodyW / 2, y: bot, width: bodyW, height: max(1.6, top - bot))).fill()
        }
        // RSI 副图
        if showRSI {
            let vals = NotchIndicator.rsi(bars)
            if vals.count == bars.count, L.rsiTop > L.rsiBottom {
                let top = L.rsiTop, bot = L.rsiBottom, hgt = top - bot
                NSColor.white.withAlphaComponent(0.018).setFill()
                NSBezierPath(rect: NSRect(x: padL, y: bot, width: plotW, height: hgt)).fill()
                for lv in [30.0, 70.0] {
                    let yy = bot + hgt * CGFloat(lv / 100)
                    NSColor.white.withAlphaComponent(0.12).setStroke()
                    let gp = NSBezierPath(); gp.move(to: NSPoint(x: padL, y: yy)); gp.line(to: NSPoint(x: w - padR, y: yy)); gp.lineWidth = 0.6; gp.setLineDash([3, 3], count: 2, phase: 0); gp.stroke()
                    let lab = "\(Int(lv))" as NSString
                    let at: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .regular), .foregroundColor: MUTED]
                    lab.draw(at: NSPoint(x: w - padR + 6, y: yy - 5), withAttributes: at)
                }
                let path = NSBezierPath()
                for i in 0..<vis.count {
                    let gi = start + i
                    let v = max(0, min(100, vals[gi]))
                    let pt = NSPoint(x: padL + CGFloat(i) * step, y: bot + hgt * CGFloat(v / 100))
                    if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
                }
                GOLD.withAlphaComponent(0.9).setStroke(); path.lineWidth = 1.15; path.stroke()
                let lastV = vals[min(vals.count - 1, end - 1)]
                label(String(format: "RSI 14  %.1f", lastV), at: NSPoint(x: padL + 4, y: top - 12), color: lastV >= 70 ? DOWN : (lastV <= 30 ? UP : GOLD), font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold))
            }
        }
        // MACD 副图
        if showMACD {
            let m = NotchIndicator.macd(bars)
            if m.dif.count == bars.count, L.macdTop > L.macdBottom {
                let top = L.macdTop, bot = L.macdBottom, hgt = top - bot
                NSColor.white.withAlphaComponent(0.018).setFill()
                NSBezierPath(rect: NSRect(x: padL, y: bot, width: plotW, height: hgt)).fill()
                var maxAbs = 1e-9
                for i in start..<end { maxAbs = max(maxAbs, max(abs(m.hist[i]), max(abs(m.dif[i]), abs(m.dea[i])))) }
                func my(_ v: Double) -> CGFloat { bot + hgt * CGFloat((v / maxAbs + 1) / 2) }
                let zero = my(0)
                NSColor.white.withAlphaComponent(0.14).setStroke()
                let zp = NSBezierPath(); zp.move(to: NSPoint(x: padL, y: zero)); zp.line(to: NSPoint(x: w - padR, y: zero)); zp.lineWidth = 0.7; zp.stroke()
                let bw = max(1.2, min(6, step * 0.42))
                for i in 0..<vis.count {
                    let gi = start + i
                    let v = m.hist[gi]
                    let cx = padL + CGFloat(i) * step
                    let yy = my(v)
                    (v >= 0 ? UP : DOWN).withAlphaComponent(v >= 0 ? 0.38 : 0.34).setFill()
                    NSBezierPath(rect: NSRect(x: cx - bw / 2, y: min(zero, yy), width: bw, height: max(0.8, abs(yy - zero)))).fill()
                }
                for (vals, col) in [(m.dif, ACCENT), (m.dea, GOLD)] {
                    let path = NSBezierPath()
                    for i in 0..<vis.count {
                        let gi = start + i
                        let pt = NSPoint(x: padL + CGFloat(i) * step, y: my(vals[gi]))
                        if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
                    }
                    col.withAlphaComponent(0.9).setStroke(); path.lineWidth = 1.0; path.stroke()
                }
                let lastI = min(bars.count - 1, end - 1)
                label(String(format: "MACD  DIF %.4g  DEA %.4g", m.dif[lastI], m.dea[lastI]), at: NSPoint(x: padL + 4, y: top - 12), color: ACCENT, font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold))
            }
        }

        // ATR 副图
        if showATR {
            let vals = NotchIndicator.atr(bars, 14)
            if vals.count == bars.count, L.atrTop > L.atrBottom {
                let top = L.atrTop, bot = L.atrBottom, hgt = top - bot
                NSColor.white.withAlphaComponent(0.018).setFill()
                NSBezierPath(rect: NSRect(x: padL, y: bot, width: plotW, height: hgt)).fill()
                var maxV = 1e-9
                for i in start..<end { maxV = max(maxV, vals[i]) }
                let path = NSBezierPath()
                for i in 0..<vis.count {
                    let gi = start + i
                    let pt = NSPoint(x: padL + CGFloat(i) * step, y: bot + hgt * CGFloat(vals[gi] / maxV))
                    if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
                }
                ACCENT.withAlphaComponent(0.85).setStroke(); path.lineWidth = 1.1; path.stroke()
                let lastV = vals[min(vals.count - 1, end - 1)]
                label(String(format: "ATR 14  %.4g", lastV), at: NSPoint(x: padL + 4, y: top - 12), color: ACCENT, font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold))
            }
        }

        // MA / BOLL
        if showMA {
            for (period, color) in [(5, GOLD), (20, ACCENT)] {
                let p = NSBezierPath(); var started = false
                for i in 0..<vis.count {
                    let gi = start + i
                    if gi >= period - 1 {
                        let avg = (0..<period).reduce(0.0) { $0 + bars[gi - $1].close } / Double(period)
                        let pt = NSPoint(x: padL + CGFloat(i) * step, y: y(avg))
                        if !started { p.move(to: pt); started = true } else { p.line(to: pt) }
                    }
                }
                color.withAlphaComponent(0.82).setStroke(); p.lineWidth = 1.2; p.stroke()
            }
        }
        if showBOLL {
            let period = 20
            let upper = NSBezierPath(), lower = NSBezierPath(), mid = NSBezierPath()
            var started = false
            for i in 0..<vis.count {
                let gi = start + i
                if gi >= period - 1 {
                    let slice = bars[(gi - period + 1)...gi].map { $0.close }
                    let avg = slice.reduce(0, +) / Double(period)
                    let varp = slice.reduce(0.0) { $0 + pow($1 - avg, 2) } / Double(period)
                    let sd = sqrt(varp)
                    let xp = padL + CGFloat(i) * step
                    let pu = NSPoint(x: xp, y: y(avg + 2 * sd)), pl = NSPoint(x: xp, y: y(avg - 2 * sd)), pm = NSPoint(x: xp, y: y(avg))
                    if !started { upper.move(to: pu); lower.move(to: pl); mid.move(to: pm); started = true }
                    else { upper.line(to: pu); lower.line(to: pl); mid.line(to: pm) }
                }
            }
            MUTED.withAlphaComponent(0.55).setStroke(); upper.lineWidth = 1; upper.stroke(); lower.lineWidth = 1; lower.stroke()
            ACCENT.withAlphaComponent(0.35).setStroke(); mid.lineWidth = 0.8; mid.stroke()
        }
        // 缠论：中枢、线段、笔
        if showChan {
            if let z = analysis.zhongshu, z.endTs >= vis.first!.ts {
                let rect = NSRect(x: x(z.startTs), y: y(z.low), width: max(8, x(z.endTs) - x(z.startTs)), height: max(2, y(z.high) - y(z.low)))
                ACCENT.withAlphaComponent(0.10).setFill(); NSBezierPath(rect: rect).fill()
                ACCENT.withAlphaComponent(0.45).setStroke(); let bp = NSBezierPath(rect: rect); bp.lineWidth = 1; bp.stroke()
                label("中枢", at: NSPoint(x: rect.minX + 3, y: rect.maxY - 13), color: ACCENT)
            }
            if let s = analysis.segment {
                let p = NSBezierPath(); p.move(to: NSPoint(x: x(s.startTs), y: y(s.startPrice))); p.line(to: NSPoint(x: x(s.endTs), y: y(s.endPrice)))
                (s.isUp ? UP : DOWN).withAlphaComponent(0.26).setStroke(); p.lineWidth = 5; p.stroke()
            }
            for p in analysis.pens {
                guard p.endTs >= vis.first!.ts, p.startTs <= vis.last!.ts else { continue }
                let path = NSBezierPath(); path.move(to: NSPoint(x: x(p.startTs), y: y(p.startPrice))); path.line(to: NSPoint(x: x(p.endTs), y: y(p.endPrice)))
                (p.isUp ? UP : DOWN).withAlphaComponent(0.9).setStroke(); path.lineWidth = 1.5; path.stroke()
            }
            if let lp = analysis.pens.last, lp.endTs >= vis.first!.ts {
                label(lp.isUp ? "向上笔" : "向下笔", at: NSPoint(x: x(lp.endTs) - 26, y: y(lp.endPrice) + (lp.isUp ? 8 : -18)), color: lp.isUp ? UP : DOWN)
            }
            if analysis.buyPoint != "—" {
                let pt = NSPoint(x: padL + CGFloat(vis.count - 1) * step, y: y(vis.last!.low))
                GOLD.setFill(); NSBezierPath(ovalIn: NSRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)).fill()
                label(analysis.buyPoint, at: NSPoint(x: pt.x - 66, y: pt.y - 18), color: GOLD)
            }
        }
        // SMC 标签
        if showSMC {
            for z in analysis.obZones + analysis.fvgZones {
                guard z.startTs <= vis.last!.ts else { continue }
                let bull = z.kind.hasPrefix("bull"); let fvg = z.kind.hasSuffix("FVG")
                let base: String
                if z.kind == "bullOB" { base = "看涨OB" } else if z.kind == "bearOB" { base = "看跌OB" } else if z.kind == "bullFVG" { base = "看涨FVG" } else { base = "看跌FVG" }
                label(base + (z.mitigated ? "·已回补" : ""), at: NSPoint(x: max(padL, x(z.startTs) + 2), y: min(priceTop - 12, y(z.high) + 2)), color: bull ? UP : DOWN)
            }
        }
        // 最新价线
        if let last = vis.last {
            let yp = y(last.close)
            ACCENT.withAlphaComponent(0.35).setStroke()
            let lp = NSBezierPath(); lp.move(to: NSPoint(x: padL, y: yp)); lp.line(to: NSPoint(x: w - padR, y: yp)); lp.lineWidth = 0.7; lp.stroke()
            let txt = fmtPrice(last.close) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .bold), .foregroundColor: NSColor.white]
            let sz = txt.size(withAttributes: attrs)
            ACCENT.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: w - padR + 2, y: yp - 8, width: sz.width + 8, height: 16), xRadius: 3, yRadius: 3).fill()
            txt.draw(at: NSPoint(x: w - padR + 6, y: yp - sz.height / 2), withAttributes: attrs)
        }
        // 盘口辅助：买墙/卖墙线 + 单图 HUD
        if let ob = obAux {
            let wallItems: [(price: Double, notional: Double, isBid: Bool, event: String?)] = [
                (ob.bidWallPrice, ob.bidWallNotional, true, ob.bidWallEvent),
                (ob.askWallPrice, ob.askWallNotional, false, ob.askWallEvent)
            ]
            for item in wallItems {
                let yy = y(item.price)
                guard yy >= priceBottom, yy <= priceTop else { continue }
                let col = item.isBid ? UP : DOWN
                col.withAlphaComponent(0.75).setStroke()
                let wp = NSBezierPath(); wp.move(to: NSPoint(x: padL, y: yy)); wp.line(to: NSPoint(x: w - padR, y: yy)); wp.lineWidth = 1.0; wp.setLineDash([7, 3], count: 2, phase: 0); wp.stroke()
                let name = item.isBid ? "买墙" : "卖墙"
                let txt = String(format: "%@ $%.2fM", name, item.notional / 1_000_000) + (item.event.map { " · \($0)" } ?? "")
                let ty = item.isBid ? yy - 15 : yy + 3
                label(txt, at: NSPoint(x: padL + 4, y: ty), color: col, font: NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .bold))
            }
            if !showsPaneTitle {
                let hud = String(format: "盘口辅助 %.0f · %@ · 买墙 %@ ($%.2fM) · 卖墙 %@ ($%.2fM) · 买/卖 %.0f/%.0f", ob.score, ob.bias, fmtPrice(ob.bidWallPrice), ob.bidWallNotional / 1_000_000, fmtPrice(ob.askWallPrice), ob.askWallNotional / 1_000_000, ob.bidPct, ob.askPct)
                label(hud, at: NSPoint(x: padL + 4, y: priceTop - 44), color: GOLD, font: NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .semibold))
            }
        }

        // 裸K结构：最近支撑/阻力 + 摆动点 + BOS/CHoCH
        if let pa = pa {
            if let sup = pa.support, let res = pa.resistance {
                for (val, name) in [(sup, "S"), (res, "R")] {
                    let yy = y(val)
                    guard yy >= priceBottom, yy <= priceTop else { continue }
                    NSColor.white.withAlphaComponent(0.22).setStroke()
                    let lp = NSBezierPath(); lp.move(to: NSPoint(x: padL, y: yy)); lp.line(to: NSPoint(x: w - padR, y: yy)); lp.lineWidth = 0.7; lp.setLineDash([6, 4], count: 2, phase: 0); lp.stroke()
                    label("\(name) \(fmtPrice(val))", at: NSPoint(x: padL + 4, y: yy + 3), color: NSColor.white.withAlphaComponent(0.55), font: NSFont.monospacedDigitSystemFont(ofSize: 8.2, weight: .semibold))
                }
            }
            let visSwings = pa.swings.filter { $0.index >= start && $0.index < end }.suffix(10)
            for sw in visSwings {
                let px = x(bars[sw.index].ts)
                let yy = y(sw.price)
                guard yy >= priceBottom, yy <= priceTop else { continue }
                let col: NSColor = sw.label.hasPrefix("H") || sw.label == "HL" ? (sw.label == "HL" ? UP : (sw.label == "HH" ? UP : DOWN)) : (sw.label == "LL" ? DOWN : UP)
                (sw.label.hasPrefix("H") ? (sw.label == "HH" ? UP : DOWN) : (sw.label == "LL" ? DOWN : UP)).withAlphaComponent(0.9).setFill()
                NSBezierPath(ovalIn: NSRect(x: px - 2, y: yy - 2, width: 4, height: 4)).fill()
                let ty = sw.isHigh ? yy + 4 : yy - 15
                label(sw.label, at: NSPoint(x: px - 9, y: ty), color: col, font: NSFont.monospacedDigitSystemFont(ofSize: 8.2, weight: .bold))
            }
            let visBreaks = pa.breaks.filter { $0.index >= start && $0.index < end }.suffix(4)
            for b in visBreaks {
                let px = x(bars[b.index].ts)
                let ty = b.isUp ? y(b.price) + 4 : y(b.price) - 15
                let txt = "\(b.kind)\(b.isUp ? "↑" : "↓")"
                label(txt, at: NSPoint(x: max(padL, px - 12), y: ty), color: b.isUp ? UP : DOWN, font: NSFont.monospacedDigitSystemFont(ofSize: 8.4, weight: .bold))
            }
        }

        // 画线：水平线 / 趋势线
        for d in drawings {
            GOLD.withAlphaComponent(0.9).setStroke()
            if d.kind == "hline" {
                let yy = y(d.price1)
                let path = NSBezierPath(); path.move(to: NSPoint(x: padL, y: yy)); path.line(to: NSPoint(x: w - padR, y: yy))
                path.lineWidth = 1.1; path.stroke()
                label(fmtPrice(d.price1), at: NSPoint(x: w - padR - 70, y: yy + 3), color: GOLD, font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .semibold))
            } else {
                let x1 = x(d.ts1), x2 = x(d.ts2)
                let yy1 = y(d.price1), yy2 = y(d.price2)
                let path = NSBezierPath(); path.move(to: NSPoint(x: x1, y: yy1)); path.line(to: NSPoint(x: x2, y: yy2))
                path.lineWidth = 1.3; path.stroke()
                for (px, py) in [(x1, yy1), (x2, yy2)] {
                    GOLD.setFill(); NSBezierPath(ovalIn: NSRect(x: px - 2.5, y: py - 2.5, width: 5, height: 5)).fill()
                }
            }
        }
        // 趋势线第一点已落，鼠标移动时给一条预览线
        if let first = pendingTrend, let hp = hover {
            GOLD.withAlphaComponent(0.5).setStroke()
            let p = NSBezierPath(); p.move(to: NSPoint(x: x(first.ts), y: y(first.price))); p.line(to: NSPoint(x: hp.x, y: hp.y))
            p.lineWidth = 1; p.setLineDash([4, 3], count: 2, phase: 0); p.stroke()
            GOLD.setFill(); NSBezierPath(ovalIn: NSRect(x: x(first.ts) - 2.5, y: y(first.price) - 2.5, width: 5, height: 5)).fill()
        }
        // 多图联动十字线：其他图按同一时间戳画竖线
        if let ts = linkedHoverTs, hover == nil {
            let lx = x(ts)
            if lx >= padL, lx <= w - padR {
                ACCENT.withAlphaComponent(0.34).setStroke()
                let lp = NSBezierPath(); lp.move(to: NSPoint(x: lx, y: priceBottom)); lp.line(to: NSPoint(x: lx, y: priceTop)); lp.lineWidth = 0.8; lp.setLineDash([3, 3], count: 2, phase: 0); lp.stroke()
            }
        }
        // 鼠标十字线 + OHLC
        if let hp = hover, hp.x >= padL, hp.x <= w - padR, hp.y >= priceBottom, hp.y <= priceTop {
            let idx = max(0, min(vis.count - 1, Int((hp.x - padL) / step)))
            let bx = padL + CGFloat(idx) * step
            NSColor.white.withAlphaComponent(0.22).setStroke()
            let v = NSBezierPath(); v.move(to: NSPoint(x: bx, y: priceBottom)); v.line(to: NSPoint(x: bx, y: priceTop)); v.lineWidth = 0.7; v.stroke()
            let hline = NSBezierPath(); hline.move(to: NSPoint(x: padL, y: hp.y)); hline.line(to: NSPoint(x: w - padR, y: hp.y)); hline.lineWidth = 0.7; hline.stroke()
            let b = vis[idx]
            let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = (interval == "1d" || interval == "4h") ? "MM-dd HH:mm" : "MM-dd HH:mm"
            let txt = "\(df.string(from: Date(timeIntervalSince1970: TimeInterval(b.ts))))  开 \(fmtPrice(b.open))  高 \(fmtPrice(b.high))  低 \(fmtPrice(b.low))  收 \(fmtPrice(b.close))  量 \(String(format: "%.4g", b.volume))"
            label(txt, at: NSPoint(x: padL + 4, y: priceTop - 16), color: NSColor.white.withAlphaComponent(0.9), font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium))
        }
        if let tv = tideVal {
            let col = tv.score >= 62 ? UP : (tv.score <= 38 ? DOWN : NSColor.white.withAlphaComponent(0.72))
            let tx = showsPaneTitle ? padL + 86 : padL + 4
            label(String(format: "潮汐 %.0f · %@", tv.score, tv.label), at: NSPoint(x: tx, y: priceTop - 30), color: col, font: NSFont.monospacedDigitSystemFont(ofSize: 9.2, weight: .bold))
        }
        if showsPaneTitle, !paneTitle.isEmpty {
            label(paneTitle, at: NSPoint(x: padL + 4, y: priceTop - 16), color: isActive ? ACCENT : NSColor.white.withAlphaComponent(0.55), font: NSFont.systemFont(ofSize: 10, weight: .bold))
        }
        if showsActiveBorder {
            (isActive ? ACCENT : NSColor.white).withAlphaComponent(isActive ? 0.5 : 0.10).setStroke()
            let b = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            b.lineWidth = isActive ? 1.4 : 0.8
            b.stroke()
        }
    }
}


// MARK: - UI 组件
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class WatchCellView: NSView {
    override var isFlipped: Bool { true }
    let symbol: String
    var onSelect: (() -> Void)?
    var selected = false { didSet { needsDisplay = true } }
    private let nameLabel = NSTextField(labelWithString: "")
    private let priceLabel = NSTextField(labelWithString: "—")
    private let pctLabel = NSTextField(labelWithString: "—")
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(symbol: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.7
        layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        nameLabel.stringValue = NAMES[symbol] ?? symbol
        nameLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.frame = NSRect(x: 12, y: 8, width: 60, height: 16)
        addSubview(nameLabel)
        pctLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        pctLabel.alignment = .right
        pctLabel.frame = NSRect(x: 84, y: 8, width: 60, height: 16)
        addSubview(pctLabel)
        priceLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        priceLabel.textColor = NSColor.white.withAlphaComponent(0.72)
        priceLabel.frame = NSRect(x: 12, y: 26, width: 132, height: 16)
        addSubview(priceLabel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t); tracking = t
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { onSelect?() }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        layer?.backgroundColor = (selected ? ACCENT.withAlphaComponent(0.13) : (hovering ? NSColor.white.withAlphaComponent(0.06) : NSColor.clear)).cgColor
        layer?.borderColor = (selected ? ACCENT.withAlphaComponent(0.45) : NSColor.white.withAlphaComponent(0.06)).cgColor
    }
    func update(_ t: Ticker24?) {
        guard let t = t else { priceLabel.stringValue = "—"; pctLabel.stringValue = "—"; pctLabel.textColor = MUTED; return }
        priceLabel.stringValue = "$" + fmtPrice(t.price)
        pctLabel.stringValue = String(format: "%+.2f%%", t.pct)
        pctLabel.textColor = t.pct >= 0 ? UP : DOWN
    }
}


// MARK: - 工作区图表槽位
final class WorkspacePane {
    var symbol: String
    var interval: String
    var bars: [KBar] = []
    var analysis: TradeAnalysis = .empty
    var busy = false
    var seq = 0
    let chart = TradeChartView()
    init(symbol: String, interval: String) {
        self.symbol = symbol
        self.interval = interval
    }
}

// MARK: - 纸面持仓行
final class PaperPositionRow: NSView {
    override var isFlipped: Bool { true }
    let position: PaperPosition
    var onClose: (() -> Void)?
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let pnlLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton(title: "平仓", target: nil, action: nil)

    init(position: PaperPosition, mark: Double?) {
        self.position = position
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.045).cgColor
        titleLabel.font = NSFont.systemFont(ofSize: 9.8, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.frame = NSRect(x: 8, y: 5, width: 150, height: 14)
        addSubview(titleLabel)
        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 8.4, weight: .regular)
        detailLabel.textColor = NSColor.white.withAlphaComponent(0.55)
        detailLabel.frame = NSRect(x: 8, y: 23, width: 156, height: 14)
        addSubview(detailLabel)
        pnlLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.6, weight: .bold)
        pnlLabel.alignment = .right
        pnlLabel.frame = NSRect(x: 160, y: 5, width: 68, height: 14)
        addSubview(pnlLabel)
        closeButton.isBordered = false; closeButton.focusRingType = .none; closeButton.wantsLayer = true
        closeButton.layer?.cornerRadius = 5
        closeButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        closeButton.layer?.borderWidth = 0.6; closeButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        closeButton.title = "平仓"
        closeButton.setAccessibilityLabel("平仓")
        closeButton.attributedTitle = NSAttributedString(string: "平仓", attributes: [.font: NSFont.systemFont(ofSize: 8.6, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        closeButton.frame = NSRect(x: 170, y: 22, width: 48, height: 17)
        closeButton.target = self; closeButton.action = #selector(closeClicked)
        addSubview(closeButton)
        update(mark: mark)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func closeClicked() { onClose?() }
    func update(mark: Double?, now: TimeInterval = Date().timeIntervalSince1970) {
        let markPrice = mark ?? position.entryPrice
        let sideText = position.side == "long" ? "多" : "空"
        let tag = position.source == "R1" ? "R1" : "纸面"
        let levText = position.leverage == floor(position.leverage) ? "\(Int(position.leverage))" : String(format: "%.1f", position.leverage)
        titleLabel.stringValue = "\(tag) · \(NAMES[position.symbol] ?? position.symbol) \(sideText) \(levText)x"
        var detail = String(format: "开 %@ → 现 %@", fmtPrice(position.entryPrice), fmtPrice(markPrice))
        if let ac = position.autoCloseAt {
            let left = max(0, ac - now)
            detail += left > 0 ? String(format: " · 剩 %dm", Int(ceil(left / 60))) : " · 即将到期"
        }
        detailLabel.stringValue = detail
        let pnl = PaperEngine.shared.unrealized(position, price: markPrice)
        let pct = position.notional > 0 ? pnl / position.notional * 100 : 0
        pnlLabel.stringValue = String(format: "%+.2f (%+.1f%%)", pnl, pct)
        pnlLabel.textColor = pnl >= 0 ? UP : DOWN
    }
}

// MARK: - 告警（价格 / 强平 / R1 / SMC 结构）
struct PriceAlert: Codable {
    var id: Int
    var symbol: String
    var above: Bool
    var target: Double
    var note: String
    var createdAt: TimeInterval
    var triggeredAt: TimeInterval?
}
struct AlertEvent: Codable {
    var id: Int
    var time: TimeInterval
    var kind: String
    var title: String
    var message: String
}

final class AlertEngine {
    static let shared = AlertEngine()
    private(set) var alerts: [PriceAlert] = []
    private(set) var events: [AlertEvent] = []
    private var cooldowns: [String: TimeInterval] = [:]
    private var lastSeenPrice: [String: Double] = [:]
    private var obImbSide: String?
    private let file: URL
    private var nextAlertID = 1
    private var nextEventID = 1
    private struct Store: Codable {
        var alerts: [PriceAlert] = []
        var events: [AlertEvent] = []
        var nextAlertID: Int = 1
        var nextEventID: Int = 1
    }
    var soundEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "nt.alert.sound") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "nt.alert.sound") }
    }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        let dir = base.appendingPathComponent("NotchTrade", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("alerts.json")
        if let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Store.self, from: data) {
            alerts = s.alerts; events = s.events; nextAlertID = s.nextAlertID; nextEventID = s.nextEventID
        }
    }
    private func save() {
        let s = Store(alerts: alerts, events: events, nextAlertID: nextAlertID, nextEventID: nextEventID)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(s) { try? data.write(to: file, options: .atomic) }
    }
    private func canFire(_ key: String, now: TimeInterval, cooldown: TimeInterval) -> Bool {
        if let last = cooldowns[key], now - last < cooldown { return false }
        cooldowns[key] = now
        return true
    }
    @discardableResult
    private func emit(kind: String, title: String, message: String, now: TimeInterval) -> AlertEvent {
        let e = AlertEvent(id: nextEventID, time: now, kind: kind, title: title, message: message)
        nextEventID += 1
        events.append(e)
        if events.count > 300 { events.removeFirst(events.count - 300) }
        return e
    }

    func add(symbol: String, above: Bool, target: Double, note: String) -> (Bool, String) {
        guard SYMBOLS.contains(symbol) else { return (false, "不支持的品种") }
        guard target.isFinite, target > 0 else { return (false, "目标价无效") }
        let a = PriceAlert(id: nextAlertID, symbol: symbol, above: above, target: target, note: note.trimmingCharacters(in: .whitespacesAndNewlines), createdAt: Date().timeIntervalSince1970, triggeredAt: nil)
        nextAlertID += 1
        alerts.append(a)
        save()
        return (true, "已添加：\(NAMES[symbol] ?? symbol) \(above ? "高于" : "低于") \(fmtPrice(target))")
    }
    func remove(id: Int) {
        alerts.removeAll { $0.id == id }
        save()
    }
    func clearTriggered() {
        alerts.removeAll { $0.triggeredAt != nil }
        save()
    }
    func clearEvents() {
        events.removeAll()
        save()
    }

    /// 价格到价 / 接近强平 / 接近止损止盈 / SMC OB·FVG 回踩。analyses 只传当前可见图的 SMC 状态。
    func check(prices: [String: Double], positions: [PaperPosition], analyses: [(String, TradeAnalysis, Bool)]) -> [AlertEvent] {
        let now = Date().timeIntervalSince1970
        var out: [AlertEvent] = []
        var didChange = false

        // 1) 价格提醒
        for i in alerts.indices where alerts[i].triggeredAt == nil {
            let a = alerts[i]
            guard let px = prices[a.symbol], px > 0 else { continue }
            if (a.above && px >= a.target) || (!a.above && px <= a.target) {
                alerts[i].triggeredAt = now
                let note = a.note.isEmpty ? "" : " · \(a.note)"
                out.append(emit(kind: "price", title: "到价提醒 · \(NAMES[a.symbol] ?? a.symbol)", message: "现价 \(fmtPrice(px)) \(a.above ? "≥" : "≤") \(fmtPrice(a.target))\(note)", now: now))
                didChange = true
            }
        }
        // 2) 持仓风险
        for p in positions {
            guard let px = prices[p.symbol], px > 0 else { continue }
            let name = NAMES[p.symbol] ?? p.symbol
            let side = p.side == "long" ? "多" : "空"
            if p.leverage > 1 {
                let liq = p.side == "long" ? p.entryPrice * (1 - 1 / p.leverage) : p.entryPrice * (1 + 1 / p.leverage)
                let entryToLiq = abs(p.entryPrice - liq)
                let adverse = p.side == "long" ? px < p.entryPrice : px > p.entryPrice
                if entryToLiq > 0, adverse, abs(px - liq) <= entryToLiq * 0.30, canFire("liq-\(p.id)", now: now, cooldown: 300) {
                    let dist = abs(px - liq) / max(px, 1e-9) * 100
                    out.append(emit(kind: "risk", title: "接近强平 · \(name) \(side) \(Int(p.leverage))x", message: String(format: "现价 %@，强平价 %@，距离约 %.2f%%，请立即处理", fmtPrice(px), fmtPrice(liq), dist), now: now))
                }
            }
            if let sl = p.stopLoss {
                let near = p.side == "long" ? (px > sl && (px - sl) / max(px, 1e-9) <= 0.004) : (px < sl && (sl - px) / max(px, 1e-9) <= 0.004)
                if near, canFire("sl-\(p.id)", now: now, cooldown: 300) {
                    out.append(emit(kind: "risk", title: "接近止损 · \(name) \(side)", message: String(format: "现价 %@，止损 %@，已进入 0.4%% 范围", fmtPrice(px), fmtPrice(sl)), now: now))
                }
            }
            if let tp = p.takeProfit {
                let near = p.side == "long" ? (px < tp && (tp - px) / max(px, 1e-9) <= 0.004) : (px > tp && (px - tp) / max(px, 1e-9) <= 0.004)
                if near, canFire("tp-\(p.id)", now: now, cooldown: 300) {
                    out.append(emit(kind: "risk", title: "接近止盈 · \(name) \(side)", message: String(format: "现价 %@，止盈 %@，已进入 0.4%% 范围", fmtPrice(px), fmtPrice(tp)), now: now))
                }
            }
        }
        // 3) SMC 结构回踩：只在“从区域外进入区域内”时提醒；启动时已经在区域内不补弹
        for (sym, a, showSMC) in analyses where showSMC {
            guard let px = prices[sym], px > 0 else { continue }
            let name = NAMES[sym] ?? sym
            let prev = lastSeenPrice[sym]
            for z in a.obZones + a.fvgZones where !z.mitigated {
                guard px >= z.low, px <= z.high else { continue }
                let wasInside = prev.map { $0 >= z.low && $0 <= z.high } ?? false
                if prev == nil || wasInside { continue }
                let isOB = z.kind.contains("OB")
                let bull = z.kind.hasPrefix("bull")
                let label = isOB ? (bull ? "看涨 OB" : "看跌 OB") : (bull ? "看涨 FVG" : "看跌 FVG")
                let key = "\(sym)|\(z.kind)|\(z.startTs)"
                if canFire(key, now: now, cooldown: 1800) {
                    out.append(emit(kind: "smc", title: "结构提醒 · \(name) 回到\(label)", message: "区域 \(fmtPrice(z.low))–\(fmtPrice(z.high)) · 现价 \(fmtPrice(px))", now: now))
                }
            }
            lastSeenPrice[sym] = px
        }
        if didChange || !out.isEmpty { save() }
        return out
    }

    /// R1 新信号（同一 15m bucket 每个币只提醒一次）
    func checkR1(hits: [(String, Double)], bucket: Int) -> [AlertEvent] {
        let now = Date().timeIntervalSince1970
        var out: [AlertEvent] = []
        for (sym, r) in hits {
            let key = "r1|\(bucket)|\(sym)"
            if canFire(key, now: now, cooldown: 0) {
                out.append(emit(kind: "r1", title: "R1 信号 · \(NAMES[sym] ?? sym) 15m \(String(format: "%.2f%%", r * 100))", message: "下一分钟开盘纸面做多 20U · 1x · 120min（只纸面，不下单）", now: now))
            }
        }
        if !out.isEmpty { save() }
        return out
    }

    /// 盘口辅助提醒：接近买/卖墙、墙减弱、买卖失衡极端。只针对 BTC 现货盘口。
    func checkOrderbook(_ a: OrderbookAux, now: TimeInterval = Date().timeIntervalSince1970) -> [AlertEvent] {
        var out: [AlertEvent] = []
        let nearPct = Double(ProcessInfo.processInfo.environment["NOTCHTRADE_OB_NEAR_PCT"] ?? "") ?? 0.0015
        let minWall = 250_000.0
        let bidDist = (a.mid - a.bidWallPrice) / max(a.mid, 1e-9)
        let askDist = (a.askWallPrice - a.mid) / max(a.mid, 1e-9)
        if a.bidWallNotional >= minWall, bidDist >= 0, bidDist <= nearPct,
           canFire("ob-near-bid-\(Int(round(a.bidWallPrice / 10)))", now: now, cooldown: 300) {
            out.append(emit(kind: "ob", title: "盘口 · 接近买墙", message: String(format: "BTC 买墙 %@（$%.2fM）距现价 %.2f%% · 现价 %@ · 看买盘能不能守住", fmtPrice(a.bidWallPrice), a.bidWallNotional / 1_000_000, bidDist * 100, fmtPrice(a.mid)), now: now))
        }
        if a.askWallNotional >= minWall, askDist >= 0, askDist <= nearPct,
           canFire("ob-near-ask-\(Int(round(a.askWallPrice / 10)))", now: now, cooldown: 300) {
            out.append(emit(kind: "ob", title: "盘口 · 接近卖墙", message: String(format: "BTC 卖墙 %@（$%.2fM）距现价 %.2f%% · 现价 %@ · 看卖盘能不能压住", fmtPrice(a.askWallPrice), a.askWallNotional / 1_000_000, askDist * 100, fmtPrice(a.mid)), now: now))
        }
        if let ev = a.bidWallEvent, canFire("ob-bid-weak-\(Int(round(a.bidWallPrice / 10)))", now: now, cooldown: 300) {
            out.append(emit(kind: "ob", title: "盘口 · \(ev)", message: String(format: "BTC 买墙 %@（现 $%.2fM）明显变薄；可能是成交吃掉或撤单，观察支撑是否失效", fmtPrice(a.bidWallPrice), a.bidWallNotional / 1_000_000), now: now))
        }
        if let ev = a.askWallEvent, canFire("ob-ask-weak-\(Int(round(a.askWallPrice / 10)))", now: now, cooldown: 300) {
            out.append(emit(kind: "ob", title: "盘口 · \(ev)", message: String(format: "BTC 卖墙 %@（现 $%.2fM）明显变薄；可能是成交吃掉或撤单，观察压力是否失效", fmtPrice(a.askWallPrice), a.askWallNotional / 1_000_000), now: now))
        }
        // 买卖失衡：66/34 进入极端，回到 42–58 才重置（避免在阈值附近来回刷）
        if a.bidPct >= 66 {
            if obImbSide != "buy" {
                obImbSide = "buy"
                if canFire("ob-imb-buy", now: now, cooldown: 120) {
                    out.append(emit(kind: "ob", title: "盘口 · 买盘偏强", message: String(format: "BTC 买卖比 %.0f/%.0f（现价 ±0.25%% 挂单）· 盘口辅助 %.0f 分；买盘承接偏强", a.bidPct, a.askPct, a.score), now: now))
                }
            }
        } else if a.askPct >= 66 {
            if obImbSide != "sell" {
                obImbSide = "sell"
                if canFire("ob-imb-sell", now: now, cooldown: 120) {
                    out.append(emit(kind: "ob", title: "盘口 · 卖盘偏强", message: String(format: "BTC 买卖比 %.0f/%.0f（现价 ±0.25%% 挂单）· 盘口辅助 %.0f 分；卖盘压制偏强", a.bidPct, a.askPct, a.score), now: now))
                }
            }
        } else if a.bidPct >= 42 && a.bidPct <= 58 {
            obImbSide = nil
        }
        if !out.isEmpty { save() }
        return out
    }
}

// MARK: - 告警中心
final class AlertRowView: NSView {
    override var isFlipped: Bool { true }
    private let alert: PriceAlert
    var onRemove: (() -> Void)?
    private let removeButton = NSButton()

    init(alert: PriceAlert) {
        self.alert = alert
        super.init(frame: NSRect(x: 0, y: 0, width: 840, height: 34))
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.035).cgColor
        layer?.cornerRadius = 6
        let sym = NSTextField(labelWithString: NAMES[alert.symbol] ?? alert.symbol)
        sym.font = NSFont.systemFont(ofSize: 10.5, weight: .bold); sym.textColor = .white
        sym.frame = NSRect(x: 10, y: 8, width: 66, height: 16); addSubview(sym)
        let cond = NSTextField(labelWithString: "\(alert.above ? "高于" : "低于") \(fmtPrice(alert.target))")
        cond.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium); cond.textColor = GOLD
        cond.frame = NSRect(x: 80, y: 8, width: 150, height: 16); addSubview(cond)
        let note = NSTextField(labelWithString: alert.note)
        note.font = NSFont.systemFont(ofSize: 9.5, weight: .regular); note.textColor = NSColor.white.withAlphaComponent(0.55)
        note.lineBreakMode = .byTruncatingTail
        note.frame = NSRect(x: 236, y: 9, width: 260, height: 14); addSubview(note)
        let triggered = alert.triggeredAt != nil
        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "HH:mm"
        let status = triggered ? "已触发 \(df.string(from: Date(timeIntervalSince1970: alert.triggeredAt!)))" : "监控中"
        let st = NSTextField(labelWithString: status)
        st.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        st.textColor = triggered ? GOLD : UP
        st.frame = NSRect(x: 500, y: 9, width: 140, height: 14); addSubview(st)
        removeButton.title = "删除"
        removeButton.isBordered = false
        removeButton.bezelStyle = .regularSquare
        removeButton.wantsLayer = true
        removeButton.layer?.cornerRadius = 5
        removeButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        removeButton.attributedTitle = NSAttributedString(string: "删除", attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.75)])
        removeButton.frame = NSRect(x: 786, y: 7, width: 46, height: 20)
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        addSubview(removeButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func removeClicked() { onRemove?() }
}

final class AlertWindowController: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    private let root = FlippedView()
    private var symbolPopup = NSPopUpButton()
    private var dirPopup = NSPopUpButton()
    private var targetField = NSTextField()
    private var noteField = NSTextField()
    private var addMsg = NSTextField(labelWithString: "")
    private var alertsScroll = NSScrollView()
    private var alertsDoc = FlippedView()
    private var rows: [AlertRowView] = []
    private var emptyLabel = NSTextField(labelWithString: "")
    private var countLabel = NSTextField(labelWithString: "")
    private var historyView = NSTextView()
    private var soundCheck = NSButton(checkboxWithTitle: "提醒声音", target: nil, action: nil)
    private var toastLabel = NSTextField(labelWithString: "")

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 680), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "NotchTrade · 告警中心"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = BG
        window.isReleasedWhenClosed = false
        window.delegate = self
        root.frame = NSRect(x: 0, y: 0, width: 920, height: 680)
        root.wantsLayer = true
        root.layer?.backgroundColor = BG.cgColor
        window.contentView = root
        build()
        window.center()
        reload()
    }

    private func mkLabel(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ size: CGFloat = 11, _ weight: NSFont.Weight = .regular, _ color: NSColor = NSColor.white.withAlphaComponent(0.82)) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.frame = NSRect(x: x, y: y, width: w, height: h)
        l.lineBreakMode = .byTruncatingTail
        return l
    }
    private func mkPanel(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ title: String) -> FlippedView {
        let p = FlippedView(frame: NSRect(x: x, y: y, width: w, height: h))
        p.wantsLayer = true
        p.layer?.backgroundColor = PANEL.withAlphaComponent(0.62).cgColor
        p.layer?.cornerRadius = 10
        p.layer?.borderWidth = 0.8
        p.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        root.addSubview(p)
        p.addSubview(mkLabel(title, 14, 9, w - 28, 16, 10, .bold, NSColor.white.withAlphaComponent(0.86)))
        return p
    }
    private func mkSmallButton(_ title: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 22) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false; b.bezelStyle = .regularSquare; b.wantsLayer = true
        b.layer?.cornerRadius = 6
        b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        b.layer?.borderWidth = 0.8
        b.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        b.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
        b.frame = NSRect(x: x, y: y, width: w, height: h)
        b.target = self; b.action = action
        return b
    }
    private func mkField(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 24) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false; f.drawsBackground = true
        f.backgroundColor = NSColor.white.withAlphaComponent(0.07)
        f.textColor = .white
        f.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        f.focusRingType = .none
        f.wantsLayer = true
        f.layer?.cornerRadius = 5
        f.frame = NSRect(x: x, y: y, width: w, height: h)
        f.delegate = self
        return f
    }

    private func build() {
        root.addSubview(mkLabel("告警中心", 24, 14, 260, 30, 22, .bold, .white))
        root.addSubview(mkLabel("价格到价 · 接近强平/止损止盈 · R1 新信号 · SMC OB/FVG 回踩 · 盘口墙/失衡", 24, 46, 640, 14, 9.5, .regular, MUTED))
        soundCheck.setButtonType(.switch)
        soundCheck.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        soundCheck.contentTintColor = NSColor.white.withAlphaComponent(0.8)
        soundCheck.frame = NSRect(x: 684, y: 18, width: 100, height: 22)
        soundCheck.target = self
        soundCheck.action = #selector(soundToggled)
        root.addSubview(soundCheck)
        let close = mkSmallButton("关闭", #selector(closeClicked), 850, 18, 50, 26)
        root.addSubview(close)

        // 添加价格提醒
        let addPanel = mkPanel(24, 74, 872, 86, "添加价格提醒")
        symbolPopup = NSPopUpButton(frame: NSRect(x: 16, y: 38, width: 92, height: 24), pullsDown: false)
        symbolPopup.addItems(withTitles: SYMBOLS.map { NAMES[$0] ?? $0 })
        symbolPopup.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        addPanel.addSubview(symbolPopup)
        dirPopup = NSPopUpButton(frame: NSRect(x: 116, y: 38, width: 78, height: 24), pullsDown: false)
        dirPopup.addItems(withTitles: ["高于", "低于"])
        dirPopup.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        addPanel.addSubview(dirPopup)
        addPanel.addSubview(mkLabel("目标价", 204, 42, 40, 14, 9, .regular, MUTED))
        targetField = mkField(248, 36, 94, 24)
        targetField.placeholderString = "例如 60000"
        addPanel.addSubview(targetField)
        addPanel.addSubview(mkLabel("备注", 352, 42, 32, 14, 9, .regular, MUTED))
        noteField = mkField(386, 36, 160, 24)
        noteField.placeholderString = "可选"
        addPanel.addSubview(noteField)
        let addBtn = NSButton(title: "添加提醒", target: self, action: #selector(addClicked))
        addBtn.isBordered = false; addBtn.bezelStyle = .regularSquare; addBtn.wantsLayer = true
        addBtn.layer?.cornerRadius = 6; addBtn.layer?.backgroundColor = GOLD.withAlphaComponent(0.22).cgColor
        addBtn.layer?.borderWidth = 0.8; addBtn.layer?.borderColor = GOLD.withAlphaComponent(0.55).cgColor
        addBtn.attributedTitle = NSAttributedString(string: "添加提醒", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.92)])
        addBtn.frame = NSRect(x: 562, y: 36, width: 82, height: 26)
        addBtn.target = self; addBtn.action = #selector(addClicked)
        addPanel.addSubview(addBtn)
        addMsg = mkLabel("", 654, 42, 200, 14, 9, .regular, GOLD)
        addPanel.addSubview(addMsg)

        // 价格提醒列表
        let alertsPanel = mkPanel(24, 172, 872, 218, "价格提醒")
        countLabel = mkLabel("", 100, 11, 200, 14, 9, .regular, MUTED)
        alertsPanel.addSubview(countLabel)
        let clearTrig = mkSmallButton("清空已触发", #selector(clearTriggeredClicked), 770, 8, 86, 20)
        alertsPanel.addSubview(clearTrig)
        alertsScroll.frame = NSRect(x: 12, y: 34, width: 848, height: 174)
        alertsScroll.drawsBackground = false
        alertsScroll.hasVerticalScroller = true
        alertsScroll.autohidesScrollers = true
        alertsScroll.borderType = .noBorder
        alertsDoc.frame = NSRect(x: 0, y: 0, width: 840, height: 1)
        alertsScroll.documentView = alertsDoc
        alertsPanel.addSubview(alertsScroll)
        emptyLabel = mkLabel("还没有价格提醒。上面填一个目标价，到价就会提醒。", 18, 72, 520, 16, 10, .regular, NSColor.white.withAlphaComponent(0.38))
        alertsPanel.addSubview(emptyLabel)

        // 提醒记录
        let histPanel = mkPanel(24, 402, 872, 224, "提醒记录")
        let clearHist = mkSmallButton("清空记录", #selector(clearEventsClicked), 770, 8, 86, 20)
        histPanel.addSubview(clearHist)
        let hs = NSScrollView(frame: NSRect(x: 12, y: 34, width: 848, height: 180))
        hs.drawsBackground = false
        hs.hasVerticalScroller = true
        hs.autohidesScrollers = true
        hs.borderType = .noBorder
        historyView.isEditable = false; historyView.isSelectable = true
        historyView.drawsBackground = false
        historyView.textColor = NSColor.white.withAlphaComponent(0.72)
        historyView.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        historyView.textContainerInset = NSSize(width: 4, height: 4)
        historyView.isHorizontallyResizable = false
        historyView.isVerticallyResizable = true
        historyView.autoresizingMask = [.width]
        historyView.textContainer?.widthTracksTextView = true
        historyView.frame = NSRect(x: 0, y: 0, width: 836, height: 180)
        hs.documentView = historyView
        histPanel.addSubview(hs)

        toastLabel = mkLabel("", 24, 642, 872, 16, 9.5, .medium, GOLD)
        root.addSubview(toastLabel)
    }

    private func skip() {}

    func reload() {
        let engine = AlertEngine.shared
        soundCheck.state = engine.soundEnabled ? .on : .off
        for r in rows { r.removeFromSuperview() }
        rows.removeAll()
        let list = engine.alerts.sorted { ($0.triggeredAt == nil ? 0 : 1, $0.id) < ($1.triggeredAt == nil ? 0 : 1, $1.id) }
        for (i, a) in list.enumerated() {
            let row = AlertRowView(alert: a)
            row.frame = NSRect(x: 4, y: CGFloat(i) * 38, width: 840, height: 34)
            row.onRemove = { [weak self] in
                AlertEngine.shared.remove(id: a.id)
                self?.reload()
            }
            alertsDoc.addSubview(row)
            rows.append(row)
        }
        alertsDoc.frame = NSRect(x: 0, y: 0, width: 840, height: max(1, CGFloat(list.count) * 38))
        emptyLabel.isHidden = !list.isEmpty
        let active = list.filter { $0.triggeredAt == nil }.count
        countLabel.stringValue = "监控中 \(active) · 已触发 \(list.count - active)"

        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "MM-dd HH:mm:ss"
        let lines = engine.events.sorted { $0.time > $1.time }.prefix(40).map { e in
            "[\(df.string(from: Date(timeIntervalSince1970: e.time)))] [\(e.kind)] \(e.title) — \(e.message)"
        }
        historyView.string = lines.isEmpty ? "还没有提醒记录。" : lines.joined(separator: "\n")
    }

    @objc private func addClicked() {
        let target = Double(targetField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        let sym = SYMBOLS[max(0, min(SYMBOLS.count - 1, symbolPopup.indexOfSelectedItem))]
        let above = dirPopup.indexOfSelectedItem == 0
        let res = AlertEngine.shared.add(symbol: sym, above: above, target: target, note: noteField.stringValue)
        addMsg.stringValue = res.1
        if res.0 {
            targetField.stringValue = ""
            noteField.stringValue = ""
            reload()
        }
    }
    @objc private func soundToggled() { AlertEngine.shared.soundEnabled = soundCheck.state == .on }
    @objc private func clearTriggeredClicked() { AlertEngine.shared.clearTriggered(); reload() }
    @objc private func clearEventsClicked() { AlertEngine.shared.clearEvents(); reload() }
    @objc private func closeClicked() { window.orderOut(nil) }
}

// MARK: - R1 前向账本（研究 A0/A1 + NotchTrade 纸面执行统一记录）
struct R1LedgerEntry: Codable {
    var key: String
    var sym: String
    var signalTs: Int
    var entryTs: Int
    var entry: Double
    var ret15: Double
    var exitTs: Int
    var exit: Double?
    var net: Double?
    var mae: Double?
    var status: String
    var chanPassed: Bool?
    var researchAvailable: Bool = false
    var paperTradeID: Int?
    var paperEntry: Double?
    var paperExit: Double?
    var paperPnl: Double?
    var paperStatus: String?
    var paperOpenedAt: Double?
    var paperClosedAt: Double?
    var paperCloseReason: String?
}

final class R1LedgerStore {
    static let shared = R1LedgerStore()
    private let file: URL
    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        let dir = base.appendingPathComponent("NotchStats", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("r1-forward.json")
    }
    func entries() -> [R1LedgerEntry] {
        guard let data = try? Data(contentsOf: file), let arr = try? JSONDecoder().decode([R1LedgerEntry].self, from: data) else { return [] }
        return arr
    }
    private func save(_ arr: [R1LedgerEntry]) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(arr) { try? data.write(to: file, options: .atomic) }
    }
    /// r1Key = "SYMBOL|bucket"；研究账本的 entryTs = bucket*900（下一分钟开盘）
    private func parse(_ r1Key: String) -> (sym: String, entryTs: Int)? {
        let parts = r1Key.split(separator: "|")
        guard parts.count == 2, let b = Int(parts[1]) else { return nil }
        return (String(parts[0]), b * 900)
    }
    func recordPaperOpen(r1Key: String, symbol: String, price: Double, tradeID: Int, openedAt: TimeInterval) {
        guard let p = parse(r1Key) else { return }
        var arr = entries()
        var idx = arr.firstIndex { $0.sym == p.sym && abs($0.entryTs - p.entryTs) <= 60 }
        if idx == nil {
            let e = R1LedgerEntry(key: "\(p.sym)|\(p.entryTs)", sym: p.sym, signalTs: p.entryTs - 60, entryTs: p.entryTs, entry: price, ret15: 0, exitTs: p.entryTs + 7200, exit: nil, net: nil, mae: nil, status: "open", chanPassed: nil, researchAvailable: false, paperTradeID: tradeID, paperEntry: price, paperExit: nil, paperPnl: nil, paperStatus: "open", paperOpenedAt: openedAt, paperClosedAt: nil, paperCloseReason: nil)
            arr.append(e)
            idx = arr.count - 1
        }
        if let i = idx {
            arr[i].paperTradeID = tradeID
            arr[i].paperEntry = price
            arr[i].paperExit = nil
            arr[i].paperPnl = nil
            arr[i].paperStatus = "open"
            arr[i].paperOpenedAt = openedAt
            arr[i].paperClosedAt = nil
            arr[i].paperCloseReason = nil
        }
        save(arr)
    }
    func recordPaperClose(trade: PaperTrade, r1Key: String) {
        guard let p = parse(r1Key) else { return }
        var arr = entries()
        var idx = arr.firstIndex { $0.paperTradeID == trade.id }
        if idx == nil { idx = arr.firstIndex { $0.sym == p.sym && abs($0.entryTs - p.entryTs) <= 60 } }
        if idx == nil {
            let e = R1LedgerEntry(key: "\(p.sym)|\(p.entryTs)", sym: p.sym, signalTs: p.entryTs - 60, entryTs: p.entryTs, entry: trade.entryPrice, ret15: 0, exitTs: p.entryTs + 7200, exit: nil, net: nil, mae: nil, status: "open", chanPassed: nil, researchAvailable: false)
            arr.append(e)
            idx = arr.count - 1
        }
        if let i = idx {
            arr[i].paperTradeID = trade.id
            arr[i].paperEntry = trade.entryPrice
            arr[i].paperExit = trade.exitPrice
            arr[i].paperPnl = trade.netPnL
            arr[i].paperStatus = "closed"
            arr[i].paperOpenedAt = trade.openedAt
            arr[i].paperClosedAt = trade.closedAt
            arr[i].paperCloseReason = trade.closeReason
        }
        save(arr)
    }
    /// 重置纸面账户时只清纸面执行字段，研究记录保留
    func clearPaperFields() {
        var arr = entries()
        for i in arr.indices {
            arr[i].paperTradeID = nil
            arr[i].paperEntry = nil
            arr[i].paperExit = nil
            arr[i].paperPnl = nil
            arr[i].paperStatus = nil
            arr[i].paperOpenedAt = nil
            arr[i].paperClosedAt = nil
            arr[i].paperCloseReason = nil
        }
        save(arr)
    }
}

final class R1LedgerWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let root = FlippedView()
    private let entriesView = NSTextView()
    private let gateLabel = NSTextField(labelWithString: "")
    private let gateBar = NSProgressIndicator()
    private let a0Label = NSTextField(labelWithString: "")
    private let a1Label = NSTextField(labelWithString: "")
    private let researchNote = NSTextField(labelWithString: "")
    private let paperLabel = NSTextField(labelWithString: "")
    private let paperLabel2 = NSTextField(labelWithString: "")
    private let paperNote = NSTextField(labelWithString: "")
    private var toast = NSTextField(labelWithString: "")

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "NotchTrade · R1 前向账本"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = BG
        window.isReleasedWhenClosed = false
        window.delegate = self
        root.frame = NSRect(x: 0, y: 0, width: 980, height: 720)
        root.wantsLayer = true
        root.layer?.backgroundColor = BG.cgColor
        window.contentView = root
        build()
        window.center()
        reload()
    }
    private func mkLabel(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ size: CGFloat = 11, _ weight: NSFont.Weight = .regular, _ color: NSColor = NSColor.white.withAlphaComponent(0.82)) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.frame = NSRect(x: x, y: y, width: w, height: h)
        l.lineBreakMode = .byTruncatingTail
        return l
    }
    private func mkPanel(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ title: String) -> FlippedView {
        let p = FlippedView(frame: NSRect(x: x, y: y, width: w, height: h))
        p.wantsLayer = true
        p.layer?.backgroundColor = PANEL.withAlphaComponent(0.62).cgColor
        p.layer?.cornerRadius = 10
        p.layer?.borderWidth = 0.8
        p.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        root.addSubview(p)
        p.addSubview(mkLabel(title, 14, 9, w - 28, 16, 10, .bold, NSColor.white.withAlphaComponent(0.86)))
        return p
    }
    private func mkButton(_ title: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 26) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false; b.bezelStyle = .regularSquare; b.wantsLayer = true
        b.layer?.cornerRadius = 7
        b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        b.layer?.borderWidth = 0.8
        b.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        b.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
        b.frame = NSRect(x: x, y: y, width: w, height: h)
        b.target = self; b.action = action
        root.addSubview(b)
        return b
    }
    private func build() {
        root.addSubview(mkLabel("R1 前向账本", 24, 14, 300, 30, 22, .bold, .white))
        root.addSubview(mkLabel("A0 / A1 研究（下一分钟开盘 · 120min） + NotchTrade 纸面执行（20U 1x · 一键/到期） · 同一份记录，不下单", 24, 46, 820, 14, 9.5, .regular, MUTED))
        _ = mkButton("刷新", #selector(refreshClicked), 842, 18, 58)
        _ = mkButton("关闭", #selector(closeClicked), 908, 18, 50)

        let rp = mkPanel(24, 74, 456, 166, "研究 A0 / A1")
        rp.addSubview(mkLabel("事件日闸门", 16, 36, 80, 14, 9, .regular, MUTED))
        gateLabel.frame = NSRect(x: 100, y: 36, width: 330, height: 14)
        gateLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.2, weight: .medium)
        gateLabel.textColor = GOLD
        rp.addSubview(gateLabel)
        gateBar.frame = NSRect(x: 16, y: 56, width: 420, height: 8)
        gateBar.style = .bar
        gateBar.isIndeterminate = false
        gateBar.minValue = 0; gateBar.maxValue = 30
        gateBar.controlSize = .small
        rp.addSubview(gateBar)
        a0Label.frame = NSRect(x: 16, y: 74, width: 424, height: 16); a0Label.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium); a0Label.textColor = NSColor.white.withAlphaComponent(0.86); rp.addSubview(a0Label)
        a1Label.frame = NSRect(x: 16, y: 94, width: 424, height: 16); a1Label.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium); a1Label.textColor = NSColor.white.withAlphaComponent(0.86); rp.addSubview(a1Label)
        researchNote.frame = NSRect(x: 16, y: 118, width: 424, height: 34); researchNote.font = NSFont.systemFont(ofSize: 8.8, weight: .regular); researchNote.textColor = MUTED; researchNote.maximumNumberOfLines = 2; researchNote.lineBreakMode = .byWordWrapping; researchNote.cell?.wraps = true; researchNote.cell?.isScrollable = false; rp.addSubview(researchNote)

        let pp = mkPanel(500, 74, 456, 166, "纸面执行（NotchTrade）")
        paperLabel.frame = NSRect(x: 16, y: 40, width: 424, height: 18); paperLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium); paperLabel.textColor = NSColor.white.withAlphaComponent(0.86); pp.addSubview(paperLabel)
        paperLabel2.frame = NSRect(x: 16, y: 66, width: 424, height: 18); paperLabel2.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium); paperLabel2.textColor = NSColor.white.withAlphaComponent(0.86); pp.addSubview(paperLabel2)
        paperNote.frame = NSRect(x: 16, y: 100, width: 424, height: 50); paperNote.font = NSFont.systemFont(ofSize: 8.8, weight: .regular); paperNote.textColor = MUTED; paperNote.maximumNumberOfLines = 3; paperNote.lineBreakMode = .byWordWrapping; paperNote.cell?.wraps = true; paperNote.cell?.isScrollable = false; pp.addSubview(paperNote)

        let ep = mkPanel(24, 254, 932, 414, "前向记录")
        let scroll = NSScrollView(frame: NSRect(x: 12, y: 34, width: 908, height: 368))
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .noBorder
        entriesView.isEditable = false; entriesView.isSelectable = true; entriesView.drawsBackground = false
        entriesView.textColor = NSColor.white.withAlphaComponent(0.74)
        entriesView.font = NSFont.monospacedDigitSystemFont(ofSize: 9.3, weight: .regular)
        entriesView.textContainerInset = NSSize(width: 4, height: 4)
        entriesView.isHorizontallyResizable = false; entriesView.isVerticallyResizable = true
        entriesView.autoresizingMask = [.width]; entriesView.textContainer?.widthTracksTextView = true
        entriesView.frame = NSRect(x: 0, y: 0, width: 896, height: 368)
        scroll.documentView = entriesView
        ep.addSubview(scroll)
        toast = mkLabel("", 24, 682, 932, 16, 9.5, .medium, GOLD)
        root.addSubview(toast)
    }
    private func pct(_ v: Double) -> String { String(format: "%.0f%%", v) }
    private func signed(_ v: Double) -> String { String(format: "%+.2f", v) }
    func reload() {
        let entries = R1LedgerStore.shared.entries()
        let research = entries.filter { $0.researchAvailable }
        let closed = research.filter { $0.status == "closed" && $0.net != nil }
        let a0Net = closed.reduce(0.0) { $0 + 20 * ($1.net ?? 0) }
        let a0Wins = closed.filter { ($0.net ?? 0) > 0 }.count
        let a1Pass = research.filter { $0.chanPassed == true }.count
        let a1Closed = closed.filter { $0.chanPassed == true }
        let a1Net = a1Closed.reduce(0.0) { $0 + 20 * ($1.net ?? 0) }
        let a1Wins = a1Closed.filter { ($0.net ?? 0) > 0 }.count
        let dayFmt = DateFormatter(); dayFmt.locale = Locale(identifier: "en_US_POSIX"); dayFmt.dateFormat = "yyyy-MM-dd"
        let days = Set(research.map { dayFmt.string(from: Date(timeIntervalSince1970: TimeInterval($0.entryTs))) }).count
        gateBar.doubleValue = Double(min(30, days))
        gateLabel.stringValue = "事件日 \(days)/30 · 研究信号 \(research.count) 笔 · 已平 \(closed.count) · 持仓 \(research.count - closed.count)"
        a0Label.stringValue = String(format: "A0 全部：净 %@U（20U/笔） · 胜率 %@", signed(a0Net), closed.isEmpty ? "—" : pct(Double(a0Wins) / Double(closed.count) * 100))
        a1Label.stringValue = String(format: "A1 缠论过滤：通过 %d/%d · 已平 %d · 净 %@U · 胜率 %@", a1Pass, research.count, a1Closed.count, signed(a1Net), a1Closed.isEmpty ? "—" : pct(Double(a1Wins) / Double(a1Closed.count) * 100))
        researchNote.stringValue = "研究规则：6 资产 15m ≤ −3% → 下一分钟开盘做多 → 120min 后开盘平；5bps/边；A1 仅把 ChanEngine.filterPass 通过的信号单独统计。"
        let papers = entries.filter { $0.paperStatus != nil }
        let pClosed = entries.filter { $0.paperStatus == "closed" }
        let pOpen = entries.filter { $0.paperStatus == "open" }
        let pNet = pClosed.reduce(0.0) { $0 + ($1.paperPnl ?? 0) }
        let pWins = pClosed.filter { ($0.paperPnl ?? 0) > 0 }.count
        paperLabel.stringValue = "已开 \(papers.count) 笔 · 已平 \(pClosed.count) · 持仓 \(pOpen.count)"
        paperLabel2.stringValue = String(format: "纸面净 %@U · 胜率 %@ · 每笔 20U 1x", signed(pNet), pClosed.isEmpty ? "—" : pct(Double(pWins) / Double(pClosed.count) * 100))
        paperNote.stringValue = "NotchTrade 一键盘按点击时现价入场、120min 后现价出场；到期/手动/强平都记入同一笔 R1；纸面净 = 平仓净额 − 开仓费；与研究的下一分钟开盘价会有差异。"

        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "MM-dd HH:mm"
        let sorted = entries.sorted { $0.entryTs > $1.entryTs }
        let lines: [String] = sorted.prefix(100).map { e in
            var parts: [String] = [df.string(from: Date(timeIntervalSince1970: TimeInterval(e.entryTs))), NAMES[e.sym] ?? e.sym, String(format: "15m %+.2f%%", e.ret15 * 100)]
            if e.researchAvailable {
                let a1 = e.chanPassed == true ? "A1✓" : (e.chanPassed == false ? "A1✗" : "A1—")
                if e.status == "closed", let x = e.exit, let n = e.net {
                    parts.append("研究 \(fmtPrice(e.entry))→\(fmtPrice(x)) 净\(String(format: "%+.2f%%", n * 100)) \(a1)")
                } else {
                    parts.append("研究 持仓 @\(fmtPrice(e.entry)) \(a1)")
                }
            } else {
                parts.append("研究 待同步")
            }
            if let ps = e.paperStatus {
                if ps == "closed", let p = e.paperPnl {
                    parts.append("纸面 已平 \(signed(p))U \(e.paperCloseReason ?? "")")
                } else {
                    parts.append("纸面 持仓 @\(fmtPrice(e.paperEntry ?? 0))")
                }
            } else {
                parts.append("纸面 未开")
            }
            return parts.joined(separator: "  |  ")
        }
        entriesView.string = lines.isEmpty ? "还没有 R1 前向记录。\n\nNotchStats 的 R1 引擎产生信号后会写入这里；NotchTrade 的「R1 一键开仓」会关联到同一条记录。\n如果当前没有信号，这张表会是空的——R1 是低频策略。" : lines.joined(separator: "\n")
    }
    @objc private func refreshClicked() { reload(); toast.stringValue = "已刷新" }
    @objc private func closeClicked() { window.orderOut(nil) }
}

// MARK: - 盘口辅助指标（BTC 现货挂单墙 + 买卖失衡 + 盘口倾向）
struct OrderbookAux {
    let time: TimeInterval
    let mid: Double
    let bidWallPrice: Double
    let bidWallNotional: Double
    let askWallPrice: Double
    let askWallNotional: Double
    let bidTotal: Double
    let askTotal: Double
    let bidPct: Double
    let askPct: Double
    let score: Double
    let bias: String
    let bidWallEvent: String?
    let askWallEvent: String?
}

final class OrderbookAuxStore {
    static let shared = OrderbookAuxStore()
    var latest: OrderbookAux?
    var onUpdate: (() -> Void)?
    private var timer: Timer?
    private var busy = false
    private var prevBidWall: (price: Double, notional: Double)?
    private var prevAskWall: (price: Double, notional: Double)?

    func start() {
        if timer != nil { return }
        fetch()
        let t = Timer(timeInterval: 2.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() { timer?.invalidate(); timer = nil }
    @objc private func tick() { fetch() }
    private func fetch() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let d = MarketData.depth(symbol: "BTCUSDT", limit: 500)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                self.apply(d)
            }
        }
    }
    private func apply(_ d: (bids: [(Double, Double)], asks: [(Double, Double)])) {
        guard !d.bids.isEmpty, !d.asks.isEmpty else { return }
        let mid = (d.bids[0].0 + d.asks[0].0) / 2
        guard mid > 0 else { return }
        let bucket: Double = 10 // BTC 价格桶 $10
        var bidBuckets: [Double: Double] = [:]
        var askBuckets: [Double: Double] = [:]
        for (p, q) in d.bids { let k = floor(p / bucket) * bucket; bidBuckets[k, default: 0] += p * q }
        for (p, q) in d.asks { let k = floor(p / bucket) * bucket; askBuckets[k, default: 0] += p * q }
        let bw = bidBuckets.max { $0.value < $1.value }
        let aw = askBuckets.max { $0.value < $1.value }
        let bwPrice = (bw?.key ?? mid) + bucket / 2
        let awPrice = (aw?.key ?? mid) + bucket / 2
        let bwNotional = bw?.value ?? 0
        let awNotional = aw?.value ?? 0
        // 用现价上下各 0.25% 的挂单名义金额比较买卖盘（避免 500 档范围不对称）
        let band = mid * 0.0025
        let bidTotal = d.bids.filter { $0.0 >= mid - band }.reduce(0.0) { $0 + $1.0 * $1.1 }
        let askTotal = d.asks.filter { $0.0 <= mid + band }.reduce(0.0) { $0 + $1.0 * $1.1 }
        let total = max(1e-9, bidTotal + askTotal)
        let imb = (bidTotal - askTotal) / total
        let wallTotal = max(1e-9, bwNotional + awNotional)
        let wallBias = (bwNotional - awNotional) / wallTotal
        let score = max(0, min(100, 50 + 30 * imb + 20 * wallBias))
        let bias = score >= 60 ? "买盘偏强" : (score <= 40 ? "卖盘偏强" : "均衡")
        // 和上一笔快照对比：同一价位附近的大墙是否明显变薄（快照无法区分成交/撤单）
        var bidEvent: String? = nil, askEvent: String? = nil
        if let pb = prevBidWall, abs(pb.price - bwPrice) <= bucket * 1.5, pb.notional >= 250_000, bwNotional < pb.notional * 0.4 {
            bidEvent = "买墙减弱"
        }
        if let pa = prevAskWall, abs(pa.price - awPrice) <= bucket * 1.5, pa.notional >= 250_000, awNotional < pa.notional * 0.4 {
            askEvent = "卖墙减弱"
        }
        prevBidWall = (bwPrice, bwNotional)
        prevAskWall = (awPrice, awNotional)
        latest = OrderbookAux(time: Date().timeIntervalSince1970, mid: mid, bidWallPrice: bwPrice, bidWallNotional: bwNotional, askWallPrice: awPrice, askWallNotional: awNotional, bidTotal: bidTotal, askTotal: askTotal, bidPct: bidTotal / total * 100, askPct: askTotal / total * 100, score: score, bias: bias, bidWallEvent: bidEvent, askWallEvent: askEvent)
        onUpdate?()
    }
}

// MARK: - BTC 盘口深度热力图（现货挂单；不是清算热力图）
struct DepthSnapshot {
    let time: TimeInterval
    let bids: [(Double, Double)]
    let asks: [(Double, Double)]
    let mid: Double
}

final class DepthHeatmapView: NSView {
    var snaps: [DepthSnapshot] = [] { didSet { needsDisplay = true } }
    private var hover: NSPoint?
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t); tracking = t
    }
    override func mouseMoved(with event: NSEvent) {
        hover = convert(event.locationInWindow, from: nil); needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hover = nil; needsDisplay = true
    }
    private let priceFmt: (Double) -> String = { v in
        let nf = NumberFormatter(); nf.numberStyle = .decimal; nf.locale = Locale(identifier: "en_US"); nf.usesGroupingSeparator = true; nf.minimumFractionDigits = 1; nf.maximumFractionDigits = 1
        return nf.string(from: NSNumber(value: v)) ?? String(format: "%.1f", v)
    }
    private func usd(_ v: Double) -> String {
        if v >= 1_000_000 { return String(format: "$%.2fM", v / 1_000_000) }
        if v >= 1_000 { return String(format: "$%.1fK", v / 1_000) }
        return String(format: "$%.0f", v)
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let w = bounds.width, h = bounds.height
        BG.setFill(); NSBezierPath(rect: bounds).fill()
        let L: CGFloat = 14, R: CGFloat = 84, T: CGFloat = 16, B: CGFloat = 28
        let pw = w - L - R, ph = h - T - B
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8.2, weight: .regular), .foregroundColor: NSColor.white.withAlphaComponent(0.45)]
        guard snaps.count >= 2, let latest = snaps.last, !latest.bids.isEmpty, !latest.asks.isEmpty else {
            let s = "正在收集 BTC 盘口深度快照…" as NSString
            let at: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: MUTED]
            let sz = s.size(withAttributes: at)
            s.draw(at: NSPoint(x: (w - sz.width) / 2, y: (h + sz.height) / 2), withAttributes: at)
            return
        }
        let allPrices = (latest.bids.map { $0.0 } + latest.asks.map { $0.0 })
        guard let rawLo = allPrices.min(), let rawHi = allPrices.max(), rawHi > rawLo else { return }
        let pad = (rawHi - rawLo) * 0.02
        let lo = rawLo - pad, hi = rawHi + pad
        let rows = max(80, min(150, Int(ph / 3.0)))
        let cols = snaps.count
        let colW = pw / CGFloat(max(1, cols))
        let rowH = ph / CGFloat(rows)
        func rowY(_ r: Int) -> CGFloat { T + ph - CGFloat(r + 1) * rowH }
        func rowFor(_ price: Double) -> Int { max(0, min(rows - 1, Int((price - lo) / (hi - lo) * Double(rows)))) }
        // 先把每个快照的挂单按价格桶聚合（名义金额），求全局最大值用于亮度归一化
        var grid: [[(bid: Double, ask: Double)]] = []
        var maxV = 1e-9
        for s in snaps {
            var b = [Double](repeating: 0, count: rows)
            var a = [Double](repeating: 0, count: rows)
            for (p, q) in s.bids { let r = rowFor(p); b[r] += p * q }
            for (p, q) in s.asks { let r = rowFor(p); a[r] += p * q }
            var cells: [(Double, Double)] = []
            for r in 0..<rows { cells.append((b[r], a[r])); maxV = max(maxV, max(b[r], a[r])) }
            grid.append(cells)
        }
        let logMax = log1p(maxV)
        // 热力格
        for c in 0..<cols {
            let x = L + CGFloat(c) * colW
            for r in 0..<rows {
                let (bid, ask) = grid[c][r]
                if bid > 0 {
                    let ratio = Double(log1p(bid) / logMax)
                    let a = 0.018 + 0.94 * CGFloat(pow(ratio, 2.3))
                    UP.withAlphaComponent(a).setFill()
                    NSBezierPath(rect: NSRect(x: x, y: rowY(r), width: colW + 0.4, height: rowH + 0.4)).fill()
                }
                if ask > 0 {
                    let ratio = Double(log1p(ask) / logMax)
                    let a = 0.018 + 0.94 * CGFloat(pow(ratio, 2.3))
                    DOWN.withAlphaComponent(a).setFill()
                    NSBezierPath(rect: NSRect(x: x, y: rowY(r), width: colW + 0.4, height: rowH + 0.4)).fill()
                }
            }
        }
        // 价格轨迹线（每个快照的中间价）与“穿墙”标记
        let midY: (Double) -> CGFloat = { p in T + CGFloat((min(hi, max(lo, p)) - lo) / (hi - lo)) * ph }
        let wallCut = maxV * 0.18
        for c in 1..<cols {
            let pm = snaps[c - 1].mid, cm = snaps[c].mid
            let r0 = rowFor(pm), r1 = rowFor(cm)
            if r0 != r1 {
                let loR = min(r0, r1), hiR = max(r0, r1)
                for r in loR...hiR where grid[c - 1][r].bid + grid[c - 1][r].ask >= wallCut {
                    let cx = L + (CGFloat(c) + 0.5) * colW
                    let cy = rowY(r) + rowH / 2
                    NSColor.black.withAlphaComponent(0.75).setStroke()
                    let bg = NSBezierPath(); bg.move(to: NSPoint(x: cx - 4, y: cy - 4)); bg.line(to: NSPoint(x: cx + 4, y: cy + 4)); bg.move(to: NSPoint(x: cx - 4, y: cy + 4)); bg.line(to: NSPoint(x: cx + 4, y: cy - 4)); bg.lineWidth = 2.6; bg.stroke()
                    NSColor.white.withAlphaComponent(0.92).setStroke()
                    let xp = NSBezierPath(); xp.move(to: NSPoint(x: cx - 3.5, y: cy - 3.5)); xp.line(to: NSPoint(x: cx + 3.5, y: cy + 3.5)); xp.move(to: NSPoint(x: cx - 3.5, y: cy + 3.5)); xp.line(to: NSPoint(x: cx + 3.5, y: cy - 3.5)); xp.lineWidth = 1.1; xp.stroke()
                }
            }
        }
        // 价格网格与刻度
        for i in 0...4 {
            let price = hi - (hi - lo) * Double(i) / 4
            let gy = T + ph * CGFloat(i) / 4
            NSColor.white.withAlphaComponent(0.08).setStroke()
            let p = NSBezierPath(); p.move(to: NSPoint(x: L, y: gy)); p.line(to: NSPoint(x: w - R, y: gy)); p.lineWidth = 0.6; p.stroke()
            let s = priceFmt(price) as NSString
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: w - R + 7, y: gy - sz.height / 2), withAttributes: attrs)
        }
        // 时间轴
        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "HH:mm:ss"
        for (i, s) in [snaps.first!, snaps[cols / 2], snaps.last!].enumerated() {
            let txt = df.string(from: Date(timeIntervalSince1970: s.time)) as NSString
            let sz = txt.size(withAttributes: attrs)
            let x: CGFloat = i == 0 ? L : (i == 1 ? L + pw / 2 - sz.width / 2 : w - R - sz.width)
            txt.draw(at: NSPoint(x: max(L, min(w - R - sz.width, x)), y: 5), withAttributes: attrs)
        }
        // 现价线
        let mid = latest.mid
        if mid >= lo, mid <= hi {
            let my = T + CGFloat((mid - lo) / (hi - lo)) * ph
            GOLD.withAlphaComponent(0.85).setStroke()
            let ml = NSBezierPath(); ml.move(to: NSPoint(x: L, y: my)); ml.line(to: NSPoint(x: w - R, y: my)); ml.lineWidth = 1.1; ml.setLineDash([4, 3], count: 2, phase: 0); ml.stroke()
            let tag = "现价 " + priceFmt(mid) as NSString
            let tagAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold), .foregroundColor: GOLD]
            let sz = tag.size(withAttributes: tagAttrs)
            let bg = NSBezierPath(roundedRect: NSRect(x: L + 6, y: my - 9, width: sz.width + 12, height: 18), xRadius: 5, yRadius: 5)
            NSColor(calibratedWhite: 0.02, alpha: 0.86).setFill(); bg.fill()
            GOLD.withAlphaComponent(0.5).setStroke(); bg.lineWidth = 0.7; bg.stroke()
            tag.draw(at: NSPoint(x: L + 12, y: my - sz.height / 2), withAttributes: tagAttrs)
        }
        // 价格轨迹线（白色，穿行于热力格上）
        let path = NSBezierPath()
        for (c, s) in snaps.enumerated() {
            let px = L + (CGFloat(c) + 0.5) * colW
            let py = midY(s.mid)
            if c == 0 { path.move(to: NSPoint(x: px, y: py)) } else { path.line(to: NSPoint(x: px, y: py)) }
        }
        NSColor.black.withAlphaComponent(0.55).setStroke()
        let shadowPath = path.copy() as! NSBezierPath; shadowPath.lineWidth = 3.4; shadowPath.stroke()
        NSColor.white.withAlphaComponent(0.95).setStroke()
        path.lineWidth = 1.8; path.stroke()
        for (c, s) in snaps.enumerated() {
            let px = L + (CGFloat(c) + 0.5) * colW
            let py = midY(s.mid)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(ovalIn: NSRect(x: px - 3.2, y: py - 3.2, width: 6.4, height: 6.4)).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: px - 2.0, y: py - 2.0, width: 4.0, height: 4.0)).fill()
        }
        // 图例
        let legend: [(String, NSColor)] = [("买盘挂单", UP), ("卖盘挂单", DOWN)]
        var lx = w - R - 318
        for (name, col) in legend {
            col.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: lx, y: h - 14, width: 9, height: 9), xRadius: 2, yRadius: 2).fill()
            let t = name as NSString
            let ta: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8.6, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.62)]
            t.draw(at: NSPoint(x: lx + 13, y: h - 15), withAttributes: ta)
            lx += 78
        }
        // 价格轨迹图例
        NSColor.white.withAlphaComponent(0.95).setStroke()
        let lg = NSBezierPath(); lg.move(to: NSPoint(x: lx, y: h - 9.5)); lg.line(to: NSPoint(x: lx + 15, y: h - 9.5)); lg.lineWidth = 1.8; lg.stroke()
        NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: lx + 6, y: h - 11.5, width: 4, height: 4)).fill()
        ("价格轨迹" as NSString).draw(at: NSPoint(x: lx + 19, y: h - 15), withAttributes: [.font: NSFont.systemFont(ofSize: 8.6, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.62)])
        lx += 88
        ("× 穿墙" as NSString).draw(at: NSPoint(x: lx, y: h - 15), withAttributes: [.font: NSFont.systemFont(ofSize: 8.6, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.72)])
        // 边框
        NSColor.white.withAlphaComponent(0.08).setStroke()
        let bp = NSBezierPath(rect: NSRect(x: L, y: T, width: pw, height: ph)); bp.lineWidth = 0.8; bp.stroke()
        // 悬停明细：时间 / 价格桶 / 买盘 / 卖盘
        if let hp = hover, hp.x >= L, hp.x <= w - R, hp.y >= T, hp.y <= T + ph, !grid.isEmpty {
            let ci = max(0, min(cols - 1, Int((hp.x - L) / max(1, colW))))
            let ri = max(0, min(rows - 1, Int((T + ph - hp.y) / max(1, rowH))))
            let cell = grid[ci][ri]
            let pLo = lo + (hi - lo) * Double(ri) / Double(rows)
            let pHi = lo + (hi - lo) * Double(ri + 1) / Double(rows)
            let cx = L + (CGFloat(ci) + 0.5) * colW
            let cy = rowY(ri) + rowH / 2
            NSColor.white.withAlphaComponent(0.35).setStroke()
            let cl = NSBezierPath(); cl.move(to: NSPoint(x: cx, y: T)); cl.line(to: NSPoint(x: cx, y: T + ph)); cl.move(to: NSPoint(x: L, y: cy)); cl.line(to: NSPoint(x: w - R, y: cy)); cl.lineWidth = 0.7; cl.setLineDash([3, 3], count: 2, phase: 0); cl.stroke()
            let lines = ["\(df.string(from: Date(timeIntervalSince1970: snaps[ci].time)))  ·  \(priceFmt(pLo))–\(priceFmt(pHi))", "买盘 \(usd(cell.bid)) / 卖盘 \(usd(cell.ask))"]
            let attrs2: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.92)]
            let sizes = lines.map { ($0 as NSString).size(withAttributes: attrs2) }
            let tw = max(sizes[0].width, sizes[1].width) + 16
            let th: CGFloat = 36
            var tx = hp.x + 12, ty = hp.y - 44
            if tx + tw > w - 6 { tx = hp.x - tw - 12 }
            if ty < 6 { ty = hp.y + 12 }
            tx = max(6, min(w - tw - 6, tx))
            let tb = NSBezierPath(roundedRect: NSRect(x: tx, y: ty, width: tw, height: th), xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 0.02, alpha: 0.92).setFill(); tb.fill()
            NSColor.white.withAlphaComponent(0.14).setStroke(); tb.lineWidth = 0.7; tb.stroke()
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: NSPoint(x: tx + 8, y: ty + 6 + CGFloat(1 - i) * 15), withAttributes: attrs2)
            }
        }
    }
}

final class DepthHeatmapWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let root = FlippedView()
    private let heatView = DepthHeatmapView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let auxLabel = NSTextField(labelWithString: "")
    private let noteLabel = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var busy = false
    private var snaps: [DepthSnapshot] = []

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 700), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "NotchTrade · BTC 盘口深度热力图"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = BG
        window.isReleasedWhenClosed = false
        window.delegate = self
        root.frame = NSRect(x: 0, y: 0, width: 1020, height: 700)
        root.wantsLayer = true
        root.layer?.backgroundColor = BG.cgColor
        window.contentView = root
        build()
        window.center()
    }
    private func mkLabel(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ size: CGFloat = 11, _ weight: NSFont.Weight = .regular, _ color: NSColor = NSColor.white.withAlphaComponent(0.82)) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.frame = NSRect(x: x, y: y, width: w, height: h)
        l.lineBreakMode = .byTruncatingTail
        return l
    }
    private func build() {
        root.addSubview(mkLabel("BTC 盘口深度热力图", 24, 14, 360, 30, 22, .bold, .white))
        root.addSubview(mkLabel("Binance BTC/USDT 现货挂单 · 每 1.5s 快照 · 最近约 90s · 亮度 = 挂单名义金额（对数）", 24, 46, 620, 14, 9.5, .regular, MUTED))
        let close = NSButton(title: "关闭", target: self, action: #selector(closeClicked))
        close.isBordered = false; close.bezelStyle = .regularSquare; close.wantsLayer = true
        close.layer?.cornerRadius = 7; close.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        close.layer?.borderWidth = 0.8; close.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        close.attributedTitle = NSAttributedString(string: "关闭", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
        close.frame = NSRect(x: 948, y: 18, width: 50, height: 26)
        close.target = self; close.action = #selector(closeClicked)
        root.addSubview(close)
        statusLabel.frame = NSRect(x: 24, y: 66, width: 972, height: 16)
        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.6, weight: .medium)
        statusLabel.textColor = GOLD
        root.addSubview(statusLabel)
        auxLabel.frame = NSRect(x: 24, y: 82, width: 972, height: 15)
        auxLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.4, weight: .semibold)
        auxLabel.textColor = NSColor.white.withAlphaComponent(0.82)
        auxLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(auxLabel)
        heatView.frame = NSRect(x: 20, y: 102, width: 980, height: 536)
        heatView.wantsLayer = true
        root.addSubview(heatView)
        noteLabel.stringValue = "怎么看：亮带 = 厚挂单墙；白色价格轨迹穿过亮带 = 价格经过/可能吃掉该价位挂单（× = 穿过厚挂单区）；亮带突然变暗或消失 = 撤单或成交（快照无法区分）；越暗 = 挂单越薄。只做 BTC 现货盘口，不是合约强平/清算热力图，不构成投资建议。"
        noteLabel.font = NSFont.systemFont(ofSize: 8.8, weight: .regular)
        noteLabel.textColor = MUTED
        noteLabel.frame = NSRect(x: 24, y: 648, width: 972, height: 38)
        noteLabel.maximumNumberOfLines = 2
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.cell?.wraps = true
        noteLabel.cell?.isScrollable = false
        root.addSubview(noteLabel)
    }
    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateAux()
        start()
    }
    func updateAux() {
        guard let a = OrderbookAuxStore.shared.latest else {
            auxLabel.stringValue = "辅助：等待盘口数据…"
            return
        }
        let ev = [a.bidWallEvent, a.askWallEvent].compactMap { $0 }.joined(separator: " / ")
        auxLabel.stringValue = String(format: "辅助：盘口 %.0f · %@ · 买墙 %@ ($%.2fM) · 卖墙 %@ ($%.2fM) · 买/卖 %.0f/%.0f%@", a.score, a.bias, heatViewPrice(a.bidWallPrice), a.bidWallNotional / 1_000_000, heatViewPrice(a.askWallPrice), a.askWallNotional / 1_000_000, a.bidPct, a.askPct, ev.isEmpty ? "" : " · " + ev)
    }
    func start() {
        if timer != nil { return }
        fetch()
        let t = Timer(timeInterval: 1.5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() {
        timer?.invalidate(); timer = nil
    }
    @objc private func tick() { fetch() }
    @objc private func closeClicked() {
        stop()
        window.orderOut(nil)
    }
    func windowWillClose(_ notification: Notification) { stop() }
    private func fetch() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let d = MarketData.depth(symbol: "BTCUSDT", limit: 500)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                guard !d.bids.isEmpty, !d.asks.isEmpty else {
                    self.statusLabel.stringValue = "深度获取失败，稍后重试…"
                    return
                }
                let mid = (d.bids[0].0 + d.asks[0].0) / 2
                let now = Date().timeIntervalSince1970
                self.snaps.append(DepthSnapshot(time: now, bids: d.bids, asks: d.asks, mid: mid))
                // 只保留最近 90 秒
                let cutoff = now - 90
                self.snaps.removeAll { $0.time < cutoff }
                self.heatView.snaps = self.snaps
                let bidNotional = d.bids.reduce(0.0) { $0 + $1.0 * $1.1 }
                let askNotional = d.asks.reduce(0.0) { $0 + $1.0 * $1.1 }
                self.statusLabel.stringValue = String(format: "快照 %d · 现价 %@ · 买盘 500 档 %@ · 卖盘 500 档 %@ · 范围 %@–%@", self.snaps.count, self.heatViewPrice(mid), self.usd(bidNotional), self.usd(askNotional), self.heatViewPrice(d.bids.last?.0 ?? mid), self.heatViewPrice(d.asks.last?.0 ?? mid))
            }
        }
    }
    private func heatViewPrice(_ v: Double) -> String {
        let nf = NumberFormatter(); nf.numberStyle = .decimal; nf.locale = Locale(identifier: "en_US"); nf.usesGroupingSeparator = true; nf.minimumFractionDigits = 1; nf.maximumFractionDigits = 1
        return nf.string(from: NSNumber(value: v)) ?? String(format: "%.1f", v)
    }
    private func usd(_ v: Double) -> String {
        if v >= 1_000_000 { return String(format: "$%.2fM", v / 1_000_000) }
        if v >= 1_000 { return String(format: "$%.1fK", v / 1_000) }
        return String(format: "$%.0f", v)
    }
    deinit { timer?.invalidate() }
}

// MARK: - R1 策略实验室（历史 1m K 线回测；研究草案，不是前向账本）
struct R1LabTrade {
    let sym: String
    let entryTs: Int
    let exitTs: Int
    let entry: Double
    let exit: Double
    let ret15: Double
    let net: Double
    let a1: Bool
}

struct R1LabVariant {
    let name: String
    let note: String
    let trades: [R1LabTrade]
}

struct R1LabReport {
    let days: Int
    let barCount: Int
    let symbolCount: Int
    let variants: [R1LabVariant]
    let seconds: Double
}

enum R1Backtester {
    static let fee = 0.0005
    static let hold = 120
    static let symbols = SYMBOLS

    /// 拉取已收盘的 15m K 线（与 NotchTrade 生产 R1 的“最后一根已收盘 15m”一致）
    static func fetch15m(_ sym: String, start: TimeInterval, completion: @escaping ([KBar]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let startMs = Int(start * 1000)
            var endTime = Int(Date().timeIntervalSince1970 * 1000)
            var all: [KBar] = []
            var guardCount = 0
            while guardCount < 40 {
                guardCount += 1
                var page: [KBar] = []
                var ok = false
                for _ in 0..<3 {
                    let url = "\(MarketData.base)/klines?symbol=\(sym)&interval=15m&limit=1000&endTime=\(endTime)"
                    if let data = MarketData.get(url, timeout: 20),
                       let raw = try? JSONSerialization.jsonObject(with: data) as? [[Any]], !raw.isEmpty {
                        for k in raw {
                            guard k.count >= 6,
                                  let ts = (k[0] as? NSNumber)?.intValue,
                                  let o = (k[1] as? NSString)?.doubleValue,
                                  let h = (k[2] as? NSString)?.doubleValue,
                                  let l = (k[3] as? NSString)?.doubleValue,
                                  let c = (k[4] as? NSString)?.doubleValue,
                                  let v = (k[5] as? NSString)?.doubleValue else { continue }
                            page.append(KBar(ts: ts / 1000, open: o, high: h, low: l, close: c, volume: v))
                        }
                        ok = true
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.8)
                }
                guard ok, let first = page.first else { break }
                all.append(contentsOf: page)
                if first.ts * 1000 <= startMs { break }
                let next = first.ts * 1000 - 1
                if next >= endTime || next <= 0 { break }
                endTime = next
            }
            let startSec = Int(start)
            var seen = Set<Int>()
            let out = all.filter { $0.ts >= startSec }.filter { seen.insert($0.ts).inserted }.sorted { $0.ts < $1.ts }
            DispatchQueue.main.async { completion(out) }
        }
    }

    static func isBottomFractal(_ bars: [KBar], _ i: Int) -> Bool {
        guard i >= 2, i + 2 < bars.count else { return false }
        let l = bars[i].low
        return l < bars[i - 1].low && l < bars[i - 2].low && l < bars[i + 1].low && l < bars[i + 2].low
    }
    static func isTopFractal(_ bars: [KBar], _ i: Int) -> Bool {
        guard i >= 2, i + 2 < bars.count else { return false }
        let h = bars[i].high
        return h > bars[i - 1].high && h > bars[i - 2].high && h > bars[i + 1].high && h > bars[i + 2].high
    }

    static func run(days: Int, completion: @escaping (R1LabReport) -> Void) {
        let start = Date().timeIntervalSince1970 - Double(days) * 86400
        let group = DispatchGroup()
        let lock = NSLock()
        var data: [String: [KBar]] = [:]
        let t0 = Date()
        for sym in symbols {
            group.enter()
            fetch15m(sym, start: start) { bars in
                lock.lock(); data[sym] = bars; lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            var a0: [R1LabTrade] = []
            var a2: [R1LabTrade] = []
            var a3: [R1LabTrade] = []
            var totalBars = 0
            for sym in symbols {
                let bars = data[sym] ?? []
                guard bars.count > 12 else { continue }
                totalBars += bars.count
                let barsPerDay = 96
                let holdBars = 8 // 120min = 8 × 15m
                let threshold = Double(ProcessInfo.processInfo.environment["NOTCHTRADE_R1_THRESHOLD"] ?? "") ?? -0.03
                var lastExit = -1
                var i = 2
                while i < bars.count - 1 {
                    if i >= lastExit {
                        let ret15 = log(bars[i].close / bars[i - 1].close)
                        if ret15 <= threshold {
                            let ei = i + 1
                            let xi = ei + holdBars
                            if xi < bars.count {
                                let e0 = bars[ei].open
                                let x0 = bars[xi].open
                                let n0 = x0 / e0 - 1 - 2 * fee
                                // A1 近似：信号时已收盘 15m 段上的 ChanLite 过滤（NotchStats 用 ChanEngine）
                                let ca = i + 1 > 30 ? ChanLite.analyze(Array(bars.prefix(i + 1))) : .empty
                                let a1 = (ca.divergence == "底背驰" && ca.pens.last?.isUp == false) || ca.buyPoint != "—"
                                a0.append(R1LabTrade(sym: sym, entryTs: bars[ei].ts, exitTs: bars[xi].ts, entry: e0, exit: x0, ret15: ret15, net: n0, a1: a1))
                                // A2 草案：信号后 2 根 15m 内出现 15m 底分型，右侧确认后下一根开盘入场，持有 8 根（120min）
                                let scanTo = min(xi, ei + 2)
                                if scanTo > ei {
                                    for f in ei...scanTo where isBottomFractal(bars, f) {
                                        let e2 = f + 3
                                        let x2 = e2 + holdBars
                                        if x2 < bars.count {
                                            let en = bars[e2].open
                                            let ex = bars[x2].open
                                            a2.append(R1LabTrade(sym: sym, entryTs: bars[e2].ts, exitTs: bars[x2].ts, entry: en, exit: ex, ret15: ret15, net: ex / en - 1 - 2 * fee, a1: a1))
                                        }
                                        break
                                    }
                                }
                                // A3 草案：A0 入场，120min 内 15m 顶分型右侧确认后提前出场
                                var exitIdx = xi
                                let topFrom = ei + 2
                                let topTo = min(xi - 3, ei + holdBars - 3)
                                if topTo >= topFrom {
                                    for f in topFrom...topTo where isTopFractal(bars, f) {
                                        let exIdx = f + 3
                                        if exIdx < xi { exitIdx = exIdx }
                                        break
                                    }
                                }
                                let ex3 = bars[exitIdx].open
                                a3.append(R1LabTrade(sym: sym, entryTs: bars[ei].ts, exitTs: bars[exitIdx].ts, entry: e0, exit: ex3, ret15: ret15, net: ex3 / e0 - 1 - 2 * fee, a1: a1))
                                lastExit = xi
                                i = xi
                                continue
                            }
                        }
                    }
                    i += 1
                }
            }
            let a1Trades = a0.filter { $0.a1 }
            let report = R1LabReport(days: days, barCount: totalBars, symbolCount: data.values.filter { !$0.isEmpty }.count, variants: [
                R1LabVariant(name: "A0", note: "原始 R1：已收盘 15m ≤−3% → 下一根 15m 开盘多 → 8 根后开盘平（120min）；与 NotchTrade R1 对齐", trades: a0),
                R1LabVariant(name: "A1*", note: "ChanLite 近似过滤（NotchStats 前向用 ChanEngine，结果不会完全一致）；仅子集统计", trades: a1Trades),
                R1LabVariant(name: "A2*", note: "研究草案：信号后 2 根 15m 内 15m 底分型确认，下一根开盘入场，持有 8 根（原计划的 1m 底分型未在此实现）", trades: a2),
                R1LabVariant(name: "A3*", note: "研究草案：A0 入场，120min 内 15m 顶分型右侧确认后提前出场（原计划的 1m 顶分型未在此实现）", trades: a3)
            ], seconds: Date().timeIntervalSince(t0))
            completion(report)
        }
    }
}

final class R1LabWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let root = FlippedView()
    private let periodPopup = NSPopUpButton()
    private let runButton = NSButton(title: "运行回测", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")
    private var textView = NSTextView()
    private var busy = false
    private var started = false

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 740), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "NotchTrade · R1 策略实验室"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = BG
        window.isReleasedWhenClosed = false
        window.delegate = self
        root.frame = NSRect(x: 0, y: 0, width: 1040, height: 740)
        root.wantsLayer = true
        root.layer?.backgroundColor = BG.cgColor
        window.contentView = root
        build()
        window.center()
    }
    private func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ size: CGFloat = 11, _ weight: NSFont.Weight = .regular, _ color: NSColor = NSColor.white.withAlphaComponent(0.82)) -> NSTextField {
        let l = NSTextField(labelWithString: text); l.font = NSFont.systemFont(ofSize: size, weight: weight); l.textColor = color; l.frame = NSRect(x: x, y: y, width: w, height: h); l.lineBreakMode = .byTruncatingTail; return l
    }
    private func build() {
        root.addSubview(label("R1 策略实验室", 24, 14, 300, 30, 22, .bold, .white))
        root.addSubview(label("历史 1m K 线回测 · 20U/笔 1x · 5bps/边 · 仅研究，不是前向账本，不构成投资建议", 24, 46, 760, 14, 9.5, .regular, MUTED))
        periodPopup.frame = NSRect(x: 24, y: 72, width: 100, height: 24)
        periodPopup.addItems(withTitles: ["近 14 天", "近 30 天", "近 60 天"])
        periodPopup.controlSize = .small
        root.addSubview(periodPopup)
        runButton.isBordered = false; runButton.bezelStyle = .regularSquare; runButton.wantsLayer = true
        runButton.layer?.cornerRadius = 7; runButton.layer?.backgroundColor = GOLD.withAlphaComponent(0.18).cgColor
        runButton.layer?.borderWidth = 0.8; runButton.layer?.borderColor = GOLD.withAlphaComponent(0.5).cgColor
        runButton.attributedTitle = NSAttributedString(string: "运行回测", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.9)])
        runButton.frame = NSRect(x: 136, y: 72, width: 80, height: 24)
        runButton.target = self; runButton.action = #selector(runClicked)
        root.addSubview(runButton)
        let close = NSButton(title: "关闭", target: self, action: #selector(closeClicked))
        close.isBordered = false; close.bezelStyle = .regularSquare; close.wantsLayer = true
        close.layer?.cornerRadius = 7; close.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        close.layer?.borderWidth = 0.8; close.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        close.attributedTitle = NSAttributedString(string: "关闭", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
        close.frame = NSRect(x: 968, y: 18, width: 50, height: 26)
        close.target = self; close.action = #selector(closeClicked)
        root.addSubview(close)
        statusLabel.frame = NSRect(x: 228, y: 78, width: 790, height: 16)
        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.4, weight: .medium)
        statusLabel.textColor = GOLD
        root.addSubview(statusLabel)
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 108, width: 1000, height: 610))
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = true
        scroll.backgroundColor = PANEL.withAlphaComponent(0.55); scroll.borderType = .noBorder
        scroll.wantsLayer = true; scroll.layer?.cornerRadius = 10; scroll.layer?.borderWidth = 0.8; scroll.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        textView.isEditable = false; textView.isSelectable = true; textView.drawsBackground = false
        textView.textColor = NSColor.white.withAlphaComponent(0.84)
        textView.font = NSFont.monospacedDigitSystemFont(ofSize: 10.2, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isHorizontallyResizable = false; textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.frame = NSRect(x: 0, y: 0, width: 988, height: 610)
        scroll.documentView = textView
        root.addSubview(scroll)
        textView.string = "点「运行回测」开始。\n\n回测范围：6 资产（BTC/ETH/SOL/BNB/XRP/黄金 PAXG）近 14/30/60 天 15m K 线。\n\n说明：\n• A0：已收盘 15m ≤ −3% → 下一根 15m 开盘做多 → 8 根后开盘平（120min）；5bps/边；20U/笔 1x；与 NotchTrade R1 对齐。\n• 回测按 15m 已收盘信号，和 NotchStats 1m 引擎的盘中触发时点可能不同。\n• A1*：用 NotchTrade 的 ChanLite 近似 A1 过滤；NotchStats 前向使用 ChanEngine，结果不会完全一致。\n• A2*：信号后 2 根 15m 内 15m 底分型确认，下一根开盘入场，持有 8 根（研究草案；原 1m 分型未实现）。\n• A3*：A0 同样入场，120min 内 15m 顶分型右侧确认后提前出场（研究草案；原 1m 分型未实现）。\n• 不含滑点、资金费率、杠杆强平；样本可能很少；A2*/A3* 为研究草案，可能与前一笔重叠。\n"
    }
    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !started { started = true; runClicked() }
    }
    @objc private func closeClicked() { window.orderOut(nil) }
    @objc private func runClicked() {
        guard !busy else { return }
        busy = true
        runButton.isEnabled = false
        let days = [14, 30, 60][max(0, min(2, periodPopup.indexOfSelectedItem))]
        statusLabel.stringValue = "正在拉取 \(days) 天 15m K 线（6 资产）并计算…"
        textView.string = "加载中，请稍候…"
        R1Backtester.run(days: days) { [weak self] report in
            guard let self = self else { return }
            self.busy = false
            self.runButton.isEnabled = true
            self.statusLabel.stringValue = String(format: "完成 · 近 %d 天 · %d 根 15m K 线 · %.1fs · 样本很少，仅研究", report.days, report.barCount, report.seconds)
            self.render(report)
        }
    }
    private func statLine(_ v: R1LabVariant) -> String {
        let n = v.trades.count
        let wins = v.trades.filter { $0.net > 0 }.count
        let sum = v.trades.reduce(0.0) { $0 + $1.net }
        let avg = n > 0 ? sum / Double(n) * 100 : 0
        var eq = 0.0, peak = 0.0, dd = 0.0
        for t in v.trades { eq += t.net * 20; peak = max(peak, eq); dd = max(dd, peak - eq) }
        let winPct = n > 0 ? Double(wins) / Double(n) * 100 : 0
        return String(format: "%@  %d 笔 · 胜率 %.0f%% · 净 %+.2fU（20U/笔）· 均 %+.2f%% · 最大回撤 %.2fU\n       %@", v.name, n, winPct, sum * 20, avg, dd, v.note)
    }
    private func render(_ r: R1LabReport) {
        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "MM-dd HH:mm"
        var out = "R1 策略实验室 · 历史回测\n"
        out += "范围：\(r.symbolCount) 资产 · 近 \(r.days) 天 · \(r.barCount) 根 15m K 线 · 20U/笔 1x · 5bps/边\n"
        out += "⚠️ 回测不是前向；A1* 用 ChanLite 近似；A2*/A3* 是研究草案；不构成投资建议。\n\n"
        for v in r.variants { out += statLine(v) + "\n\n" }
        out += "—— 最近 A0 交易（最多 30 笔）——\n"
        let a0 = r.variants.first?.trades ?? []
        if a0.isEmpty {
            out += "样本期内没有 A0 信号。R1 是低频策略，样本期短时可能只有 0–几笔；可切近 30/60 天再看。\n"
        } else {
            for t in a0.sorted(by: { $0.entryTs > $1.entryTs }).prefix(30) {
                out += String(format: "%@  %@  15m %+.2f%%  %@→%@  净%+.2f%%  %@\n", df.string(from: Date(timeIntervalSince1970: TimeInterval(t.entryTs))), NAMES[t.sym] ?? t.sym, t.ret15 * 100, fmtPrice(t.entry), fmtPrice(t.exit), t.net * 100, t.a1 ? "A1✓" : "A1✗")
            }
        }
        out += "\n提示：A2* 可能在信号后等底分型才入场；A3* 可能提前出场减少持仓时间；结果都要和前向账本分开看。\n"
        textView.string = out
    }
}

// MARK: - 交易复盘
final class EquityCurveView: NSView {
    var points: [(Double, Double)] = [] { didSet { needsDisplay = true } }
    private func signed(_ v: Double) -> String { String(format: "%+.2f", v) }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let w = bounds.width, h = bounds.height
        let L: CGFloat = 46, R: CGFloat = 12, T: CGFloat = 12, B: CGFloat = 22
        let pw = w - L - R, ph = h - T - B
        guard pw > 20, ph > 20 else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular), .foregroundColor: NSColor.white.withAlphaComponent(0.4)]
        guard points.count >= 2 else {
            "还没有交易记录，先开一单纸面交易".draw(at: NSPoint(x: L + 8, y: T + ph / 2), withAttributes: attrs)
            return
        }
        let vals = points.map { $0.1 }
        let lo = min(vals.min() ?? 0, 10_000), hi = max(vals.max() ?? 10_000, 10_000)
        let span = max(1, hi - lo)
        let yLo = lo - span * 0.12, yHi = hi + span * 0.12
        let t0 = points.first!.0
        let t1 = max(points.last!.0, t0 + 1)
        func X(_ t: Double) -> CGFloat { L + CGFloat((t - t0) / (t1 - t0)) * pw }
        func Y(_ v: Double) -> CGFloat { T + CGFloat((v - yLo) / (yHi - yLo)) * ph }
        // 网格与 y 轴
        for i in 0...4 {
            let gy = T + ph * CGFloat(i) / 4
            NSColor.white.withAlphaComponent(0.055).setStroke()
            let p = NSBezierPath(); p.move(to: NSPoint(x: L, y: gy)); p.line(to: NSPoint(x: w - R, y: gy)); p.lineWidth = 0.7; p.stroke()
            let v = yHi - (yHi - yLo) * Double(i) / 4
            let labFmt = (yHi - yLo) < 2 ? "%.3f" : ((yHi - yLo) < 20 ? "%.2f" : "%.0f")
            let s = String(format: labFmt, v) as NSString
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: L - sz.width - 5, y: gy - sz.height / 2), withAttributes: attrs)
        }
        // 起点 10,000 基准线
        NSColor.white.withAlphaComponent(0.14).setStroke()
        let base = NSBezierPath(); base.move(to: NSPoint(x: L, y: Y(10_000))); base.line(to: NSPoint(x: w - R, y: Y(10_000))); base.lineWidth = 0.8; base.setLineDash([4, 4], count: 2, phase: 0); base.stroke()
        // 面积 + 净值曲线
        let line = NSBezierPath(); let area = NSBezierPath()
        for (i, p) in points.enumerated() {
            let pt = NSPoint(x: X(p.0), y: Y(p.1))
            if i == 0 { line.move(to: pt); area.move(to: NSPoint(x: pt.x, y: T + ph)); area.line(to: pt) } else { line.line(to: pt); area.line(to: pt) }
        }
        let lastX = X(points.last!.0)
        area.line(to: NSPoint(x: lastX, y: T + ph)); area.close()
        NSGradient(colors: [ACCENT.withAlphaComponent(0.28), ACCENT.withAlphaComponent(0.02)])?.draw(in: area, angle: -90)
        ACCENT.setStroke(); line.lineWidth = 1.8; line.stroke()
        // 终点
        let last = points.last!
        let end = NSPoint(x: X(last.0), y: Y(last.1))
        ACCENT.setFill(); NSBezierPath(ovalIn: NSRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6)).fill()
        let s = String(format: "%.2f", last.1) as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: min(w - sz.width - 4, end.x - sz.width - 6), y: end.y + 4), withAttributes: attrs)
        // 时间轴
        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "MM-dd HH:mm"
        let left = df.string(from: Date(timeIntervalSince1970: t0)) as NSString
        left.draw(at: NSPoint(x: L, y: T + ph + 6), withAttributes: attrs)
        let right = df.string(from: Date(timeIntervalSince1970: points.last!.0)) as NSString
        let rsz = right.size(withAttributes: attrs)
        right.draw(at: NSPoint(x: w - R - rsz.width, y: T + ph + 6), withAttributes: attrs)
    }
}

final class ReviewWindowController: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    private let priceProvider: () -> [String: Double]
    private let root = FlippedView()
    private let equityView = EquityCurveView()
    private var accountLabel = NSTextField(labelWithString: "")
    private var kv: [String: NSTextField] = [:]
    private var breakViews: [NSTextView] = []
    private var recentView = NSTextView()
    private var riskFields: [NSTextField] = []
    private var riskStatus = NSTextField(labelWithString: "")
    private var toastLabel = NSTextField(labelWithString: "")

    init(priceProvider: @escaping () -> [String: Double]) {
        self.priceProvider = priceProvider
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 780), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "NotchTrade · 交易复盘"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = BG
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 980, height: 740)
        window.delegate = self
        root.frame = NSRect(x: 0, y: 0, width: 1040, height: 780)
        root.wantsLayer = true
        root.layer?.backgroundColor = BG.cgColor
        window.contentView = root
        build()
        window.center()
        reload()
    }

    private func mkLabel(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ size: CGFloat = 11, _ weight: NSFont.Weight = .regular, _ color: NSColor = NSColor.white.withAlphaComponent(0.82)) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.frame = NSRect(x: x, y: y, width: w, height: h)
        l.lineBreakMode = .byTruncatingTail
        return l
    }
    private func mkPanel(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ title: String) -> FlippedView {
        let p = FlippedView(frame: NSRect(x: x, y: y, width: w, height: h))
        p.wantsLayer = true
        p.layer?.backgroundColor = PANEL.withAlphaComponent(0.62).cgColor
        p.layer?.cornerRadius = 10
        p.layer?.borderWidth = 0.8
        p.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        root.addSubview(p)
        let t = mkLabel(title, 14, 9, w - 28, 16, 10, .bold, NSColor.white.withAlphaComponent(0.86))
        p.addSubview(t)
        return p
    }
    private func mkButton(_ title: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.wantsLayer = true
        b.layer?.cornerRadius = 7
        b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        b.layer?.borderWidth = 0.8
        b.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        b.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
        b.frame = NSRect(x: x, y: y, width: w, height: h)
        b.target = self
        b.action = action
        root.addSubview(b)
        return b
    }
    private func mkText(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ size: CGFloat = 9.5) -> NSTextView {
        let t = NSTextView(frame: NSRect(x: x, y: y, width: w, height: h))
        t.isEditable = false
        t.isSelectable = true
        t.drawsBackground = false
        t.textColor = NSColor.white.withAlphaComponent(0.74)
        t.font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        t.textContainerInset = NSSize(width: 0, height: 2)
        t.isHorizontallyResizable = false
        t.isVerticallyResizable = false
        t.autoresizingMask = []
        return t
    }
    private func mkField(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 22) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = true
        f.backgroundColor = NSColor.white.withAlphaComponent(0.07)
        f.textColor = .white
        f.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        f.focusRingType = .none
        f.wantsLayer = true
        f.layer?.cornerRadius = 5
        f.frame = NSRect(x: x, y: y, width: w, height: h)
        f.delegate = self
        return f
    }

    private func build() {
        root.addSubview(mkLabel("交易复盘", 24, 14, 260, 30, 22, .bold, .white))
        root.addSubview(mkLabel("纸面账户 · 只读本地记录 · 不接 API key、不下单、不碰资金", 24, 46, 600, 14, 9.5, .regular, MUTED))
        toastLabel = mkLabel("", 760, 46, 256, 14, 9.5, .medium, GOLD)
        toastLabel.alignment = .right
        root.addSubview(toastLabel)
        _ = mkButton("刷新", #selector(refreshClicked), 900, 18, 62, 26)
        _ = mkButton("导出 CSV", #selector(exportClicked), 822, 18, 72, 26)
        _ = mkButton("关闭", #selector(closeClicked), 968, 18, 50, 26)

        accountLabel = mkLabel("", 24, 64, 980, 16, 10.5, .medium, NSColor.white.withAlphaComponent(0.78))
        accountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        root.addSubview(accountLabel)

        // 净值曲线
        let eqPanel = mkPanel(24, 88, 640, 232, "净值曲线")
        equityView.frame = NSRect(x: 10, y: 32, width: 620, height: 190)
        eqPanel.addSubview(equityView)

        // 关键指标
        let kPanel = mkPanel(676, 88, 340, 232, "关键指标")
        let metrics: [(String, String)] = [("net", "净盈亏"), ("win", "胜率"), ("pf", "盈亏比"), ("dd", "最大回撤"), ("avgW", "平均盈利"), ("avgL", "平均亏损"), ("r", "平均 R"), ("fee", "手续费")]
        for (i, m) in metrics.enumerated() {
            let col = i % 2, row = i / 2
            let x: CGFloat = 16 + CGFloat(col) * 162
            let y: CGFloat = 32 + CGFloat(row) * 47
            kPanel.addSubview(mkLabel(m.1, x, y, 150, 14, 9, .regular, MUTED))
            let v = mkLabel("—", x, y + 15, 150, 22, 14, .bold, .white)
            v.font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold)
            kPanel.addSubview(v)
            kv[m.0] = v
        }

        // 分维度
        let bPanel = mkPanel(24, 330, 992, 162, "分维度统计")
        let cols = ["按来源", "按品种", "按杠杆"]
        for (i, c) in cols.enumerated() {
            let x = 16 + CGFloat(i) * 330
            bPanel.addSubview(mkLabel(c, x, 30, 300, 14, 9.5, .semibold, ACCENT))
            let t = mkText(x, 46, 306, 102, 9.6)
            bPanel.addSubview(t)
            breakViews.append(t)
        }

        // 最近交易
        let rPanel = mkPanel(24, 502, 992, 192, "最近交易")
        recentView = mkText(14, 32, 964, 146, 9.5)
        rPanel.addSubview(recentView)

        // 风控
        let riskPanel = mkPanel(24, 704, 992, 62, "风控（只约束手动单；R1 研究单保持固定规则）")
        let specs: [(String, String, CGFloat, CGFloat)] = [("最大杠杆", "max", 14, 44), ("日亏损限额", "daily", 128, 62)]
        for s in specs {
            riskPanel.addSubview(mkLabel(s.0, s.2, 29, 76, 14, 9, .regular, MUTED))
            let f = mkField(s.2 + 66, 25, s.3, 22)
            riskPanel.addSubview(f)
            riskFields.append(f)
        }
        riskPanel.addSubview(mkLabel("已删除连亏冷却期：连续亏损不再暂停手动单（日亏损限额仍保留）", 270, 30, 300, 14, 8.8, .regular, MUTED))
        let save = NSButton(title: "保存风控", target: self, action: #selector(saveRiskClicked))
        save.isBordered = false; save.bezelStyle = .regularSquare; save.wantsLayer = true
        save.layer?.cornerRadius = 6; save.layer?.backgroundColor = GOLD.withAlphaComponent(0.18).cgColor
        save.layer?.borderWidth = 0.8; save.layer?.borderColor = GOLD.withAlphaComponent(0.5).cgColor
        save.attributedTitle = NSAttributedString(string: "保存风控", attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.9)])
        save.frame = NSRect(x: 590, y: 26, width: 68, height: 22)
        save.target = self; save.action = #selector(saveRiskClicked)
        riskPanel.addSubview(save)
        riskStatus = mkLabel("", 668, 29, 310, 14, 9, .regular, MUTED)
        riskStatus.alignment = .right
        riskPanel.addSubview(riskStatus)
    }

    private func signed(_ v: Double) -> String { String(format: "%+.2f", v) }
    private func fmtR(_ v: Double?) -> String { v.map { String(format: "%+.2fR", $0) } ?? "—" }
    private func setKV(_ key: String, _ text: String, _ color: NSColor = .white) {
        guard let l = kv[key] else { return }
        l.stringValue = text
        l.textColor = color
    }

    func reload() {
        let pe = PaperEngine.shared
        let prices = priceProvider()
        let trades = pe.state.trades
        let nets = trades.map { $0.netPnL }
        let wins = nets.filter { $0 > 0 }
        let losses = nets.filter { $0 < 0 }
        let net = nets.reduce(0, +)
        let eq = pe.equity(prices: prices)
        accountLabel.stringValue = String(format: "余额 %.2f  ·  净值 %.2f  ·  可用 %.2f  ·  已平 %d 笔  ·  持仓 %d 笔", pe.state.balance, eq, pe.available, trades.count, pe.state.positions.count)

        let series = pe.equitySeries(prices: prices)
        equityView.points = series
        let winRate = trades.isEmpty ? nil : Double(wins.count) / Double(trades.count) * 100
        let pf: Double? = losses.isEmpty ? (wins.isEmpty ? nil : 999) : wins.reduce(0, +) / abs(losses.reduce(0, +))
        var peak = series.first?.1 ?? 10_000, maxDD = 0.0
        for p in series { peak = max(peak, p.1); if peak > 0 { maxDD = max(maxDD, (peak - p.1) / peak * 100) } }
        let avgW = wins.isEmpty ? nil : wins.reduce(0, +) / Double(wins.count)
        let avgL = losses.isEmpty ? nil : losses.reduce(0, +) / Double(losses.count)
        let rs = trades.compactMap { $0.rMultiple }
        let avgR = rs.isEmpty ? nil : rs.reduce(0, +) / Double(rs.count)
        let fee = trades.reduce(0.0) { $0 + $1.fee }

        setKV("net", signed(net), net >= 0 ? UP : DOWN)
        setKV("win", winRate.map { String(format: "%.0f%%", $0) } ?? "—", (winRate ?? 0) >= 50 ? UP : .white)
        if let pf = pf {
            setKV("pf", pf >= 999 ? "∞" : String(format: "%.2f", pf), pf >= 1 ? UP : DOWN)
        } else { setKV("pf", "—") }
        setKV("dd", String(format: "%.3f%%", maxDD), maxDD > 0 ? DOWN : .white)
        setKV("avgW", avgW.map { signed($0) } ?? "—", UP)
        setKV("avgL", avgL.map { signed($0) } ?? "—", DOWN)
        setKV("r", avgR.map { String(format: "%+.2fR", $0) } ?? "—", (avgR ?? 0) >= 0 ? UP : DOWN)
        setKV("fee", String(format: "%.2f", fee), NSColor.white.withAlphaComponent(0.8))

        func group(_ name: (PaperTrade) -> String, order: [String]) -> String {
            var map: [String: (n: Int, net: Double, w: Int)] = [:]
            for t in trades {
                let k = name(t)
                var v = map[k] ?? (0, 0, 0)
                v.n += 1; v.net += t.netPnL; if t.netPnL > 0 { v.w += 1 }
                map[k] = v
            }
            let keys = order.filter { map[$0] != nil } + map.keys.filter { !order.contains($0) }.sorted()
            if keys.isEmpty { return "还没有数据" }
            return keys.map { k in
                let v = map[k]!
                return String(format: "%@  %d 笔  净 %@  胜 %.0f%%", k, v.n, signed(v.net), Double(v.w) / Double(max(1, v.n)) * 100)
            }.joined(separator: "\n")
        }
        breakViews[0].string = group({ $0.source == "R1" ? "R1" : "手动" }, order: ["手动", "R1"])
        breakViews[1].string = group({ NAMES[$0.symbol] ?? $0.symbol }, order: SYMBOLS.map { NAMES[$0] ?? $0 })
        breakViews[2].string = group({ t in
            if t.leverage <= 1.001 { return "1x" }
            if t.leverage <= 5.001 { return "2–5x" }
            if t.leverage <= 20.001 { return "6–20x" }
            if t.leverage <= 50.001 { return "21–50x" }
            return "51–130x"
        }, order: ["1x", "2–5x", "6–20x", "21–50x", "51–130x"])

        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "MM-dd HH:mm"
        let lines = trades.sorted { $0.closedAt > $1.closedAt }.prefix(10).map { t -> String in
            let side = t.side == "long" ? "多" : "空"
            let tag = t.source == "R1" ? "R1" : "纸"
            let r = t.rMultiple.map { String(format: " %+.2fR", $0) } ?? ""
            return String(format: "%@ %@ %@ %@%gx %@→%@  %.0fU  净%+.2f%@  %@", df.string(from: Date(timeIntervalSince1970: t.closedAt)), tag, NAMES[t.symbol] ?? t.symbol, side, t.leverage, fmtPrice(t.entryPrice), fmtPrice(t.exitPrice), t.notional, t.netPnL, r, t.closeReason)
        }
        recentView.string = lines.isEmpty ? "还没有已平仓交易。开一单纸面交易后，这里会记录每一笔。" : lines.joined(separator: "\n")
        loadRiskFields()
        updateRiskStatus()
    }

    private func loadRiskFields() {
        let c = RiskStore.shared.config
        guard riskFields.count == 2 else { return }
        riskFields[0].stringValue = String(format: "%g", c.maxLeverage)
        riskFields[1].stringValue = String(format: "%g", c.dailyLossLimit)
    }
    private func updateRiskStatus() {
        let c = RiskStore.shared.config
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let trades = PaperEngine.shared.state.trades.sorted { $0.closedAt < $1.closedAt }
        let todayNet = trades.filter { $0.closedAt >= today }.reduce(0.0) { $0 + $1.netPnL }
        var lossRun = 0
        for t in trades.reversed() { if t.netPnL < 0 { lossRun += 1 } else { break } }
        let status: String
        if c.dailyLossLimit > 0, todayNet <= -c.dailyLossLimit {
            status = "今日已触发亏损限额 · 手动单暂停"
        } else {
            status = "今日净 \(signed(todayNet)) · 连亏 \(lossRun) 笔 · 手动单可开"
        }
        riskStatus.stringValue = status
        riskStatus.toolTip = "最大杠杆 \(Int(c.maxLeverage))x · 日限额 \(c.dailyLossLimit > 0 ? String(format: "%.0fU", c.dailyLossLimit) : "关闭") · 已无连亏冷却期"
        riskStatus.textColor = riskStatus.stringValue.contains("暂停") ? GOLD : MUTED
    }

    @objc private func refreshClicked() { reload(); toastLabel.stringValue = "已刷新" }
    @objc private func closeClicked() { window.orderOut(nil) }
    @objc private func saveRiskClicked() {
        window.makeFirstResponder(nil)
        guard riskFields.count == 2,
              let lev = Double(riskFields[0].stringValue.trimmingCharacters(in: .whitespaces)), lev >= 1, lev <= 130,
              let daily = Double(riskFields[1].stringValue.trimmingCharacters(in: .whitespaces)), daily >= 0 else {
            toastLabel.stringValue = "风控格式不对：杠杆 1–130，日限额 ≥0"
            return
        }
        RiskStore.shared.save(RiskConfig(maxLeverage: lev, dailyLossLimit: daily))
        reload()
        toastLabel.stringValue = "风控已保存"
    }
    @objc private func exportClicked() {
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyyMMdd-HHmmss"
        let dir = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory() + "/Desktop")
        let url = dir.appendingPathComponent("NotchTrade-trades-\(df.string(from: Date())).csv")
        var csv = "id,closedAt,symbol,side,leverage,notional,entryPrice,exitPrice,qty,pnl,entryFee,totalFee,netPnl,rMultiple,source,closeReason,openedAt\n"
        let iso = ISO8601DateFormatter()
        for t in PaperEngine.shared.state.trades.sorted(by: { $0.closedAt < $1.closedAt }) {
            let cols: [String] = [
                "\(t.id)", iso.string(from: Date(timeIntervalSince1970: t.closedAt)), t.symbol, t.side, String(format: "%g", t.leverage), String(format: "%.4f", t.notional), String(format: "%.6f", t.entryPrice), String(format: "%.6f", t.exitPrice), String(format: "%.8f", t.qty), String(format: "%.6f", t.pnl), String(format: "%.6f", t.notional * 0.0005), String(format: "%.6f", t.fee), String(format: "%.6f", t.netPnL), t.rMultiple.map { String(format: "%.4f", $0) } ?? "", t.source, t.closeReason, iso.string(from: Date(timeIntervalSince1970: t.openedAt))
            ]
            csv += cols.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",") + "\n"
        }
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            toastLabel.stringValue = "已导出到桌面：\(url.lastPathComponent)"
            toastLabel.toolTip = url.path
        } catch {
            toastLabel.stringValue = "导出失败：\(error.localizedDescription)"
        }
    }
}

final class TradeWindowController: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    private let root = FlippedView()
    private var panes: [WorkspacePane] = []
    private var activePane = 0
    private var paneCount = 1
    private var chart: TradeChartView { panes[activePane].chart }
    private var symbol: String {
        get { panes[activePane].symbol }
        set { panes[activePane].symbol = newValue }
    }
    private var interval: String {
        get { panes[activePane].interval }
        set { panes[activePane].interval = newValue }
    }
    private var bars: [KBar] { panes[activePane].bars }
    private var cells: [String: WatchCellView] = [:]
    private var watchGroupPopup: NSPopUpButton!
    private var watchGroup = "all"
    private var tickers: [String: Ticker24] = [:]
    private var r1Count = 0
    private var r1Last = "无信号"
    private var lastR1Bucket = -1
    private var timer: Timer?
    private var tTicker = 0
    private var tR1 = 0
    private var r1Busy = false

    private let symbolLabel = NSTextField(labelWithString: "BTC/USDT")
    private let priceLabel = NSTextField(labelWithString: "—")
    private let changeLabel = NSTextField(labelWithString: "—")
    private let hlLabel = NSTextField(labelWithString: "")
    private let r1Label = NSTextField(wrappingLabelWithString: "")
    private let chanLabel = NSTextField(wrappingLabelWithString: "")
    private let bookLabel = NSTextField(wrappingLabelWithString: "")
    private var intervalButtons: [String: NSButton] = [:]
    private var indicatorButtons: [String: NSButton] = [:]
    private var topBar: FlippedView!
    private var sidePanel: FlippedView!
    private var rightPanel: FlippedView!
    private var bottomBar: FlippedView!
    private var watchNote: NSTextField!
    private var hintLabel: NSTextField!
    private var fullScreenButton: NSButton!
    private var zoomOutBtn: NSButton!
    private var zoomInBtn: NSButton!
    private var zoomResetBtn: NSButton!
    // 纸面交易面板
    private var tradeDrawer: FlippedView!
    private var tradeToggleButton: NSButton!
    private var tradeOpen = true
    private var layoutButton: NSButton!
    private var drawButton: NSButton!
    private var clearDrawButton: NSButton!
    private var keyMonitor: Any?
    private var orderSide = "long"
    private var orderLeverage = 1.0
    private var sideButtons: [String: NSButton] = [:]
    private var levButtons: [Double: NSButton] = [:]
    private let sizeField = NSTextField()
    private let levField = NSTextField()
    private let slField = NSTextField()
    private let tpField = NSTextField()
    private var openButton: NSButton!
    private var ticketMsg = NSTextField(labelWithString: "")
    private var ticketSummary = NSTextField(labelWithString: "")
    private var lastOpenAttempt: TimeInterval = 0
    private var r1TradeButton: NSButton!
    private let positionsScroll = NSScrollView()
    private let positionsDoc = FlippedView()
    private var positionsEmpty = NSTextField(labelWithString: "暂无持仓")
    private var positionsCountLabel = NSTextField(labelWithString: "")
    private var positionRows: [Int: PaperPositionRow] = [:]
    private let logScroll = NSScrollView()
    private let logText = NSTextView()
    private var accountLabel = NSTextField(wrappingLabelWithString: "")
    private var resetButton: NSButton!
    private var reviewButton: NSButton!
    private var reviewWC: ReviewWindowController?
    private var alertButton: NSButton!
    private var indicatorButton: NSButton!
    private var r1LedgerButton: NSButton!
    private var r1LedgerWC: R1LedgerWindowController?
    private var r1LabButton: NSButton!
    private var r1LabWC: R1LabWindowController?
    private var heatmapButton: NSButton!
    private var heatmapWC: DepthHeatmapWindowController?
    private var alertWC: AlertWindowController?
    private var alertBanner: NSView?
    private var alertQueue: [AlertEvent] = []
    private var alertBannerWork: DispatchWorkItem?
    private var latestPrices: [String: Double] = [:]
    private var r1Signals: [(String, Double)] = []
    private var r1SignalBucket = 0

    override init() {
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let initialFrame = screen.visibleFrame // 点开直接占满桌面（保留菜单栏 / Dock）；也可再点全屏隐藏菜单栏
        window = NSWindow(contentRect: initialFrame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "NotchTrade · 看盘终端"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = BG
        window.minSize = NSSize(width: 1240, height: 740)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.setFrame(initialFrame, display: false)
        root.frame = NSRect(origin: .zero, size: initialFrame.size)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = BG.cgColor
        window.contentView = root
        panes = SYMBOLS.map { WorkspacePane(symbol: $0, interval: "15m") }
        for (i, p) in panes.enumerated() {
            p.chart.symbol = p.symbol
            p.chart.interval = p.interval
            p.chart.paneTitle = "\(NAMES[p.symbol] ?? p.symbol) · \(p.interval)"
            p.chart.isHidden = i != 0
            p.chart.onActivate = { [weak self] in self?.activatePane(i) }
            p.chart.onDrawingFinished = { [weak self] in self?.updateDrawButton() }
            p.chart.onHoverTs = { [weak self] ts in
                guard let self = self else { return }
                for q in self.panes { q.chart.linkedHoverTs = ts; q.chart.needsDisplay = true }
            }
            root.addSubview(p.chart)
        }
        buildUI()
        layoutUI()
        start()
        OrderbookAuxStore.shared.onUpdate = { [weak self] in
            self?.panes.forEach { $0.chart.needsDisplay = true }
            self?.heatmapWC?.updateAux()
            if let a = OrderbookAuxStore.shared.latest {
                self?.publishAlerts(AlertEngine.shared.checkOrderbook(a))
            }
        }
        OrderbookAuxStore.shared.start()
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { timer?.invalidate() }
    func windowDidResize(_ notification: Notification) { layoutUI() }
    func windowDidEnterFullScreen(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.layoutUI() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.updateFullScreenButton() }
        updateFullScreenButton()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.layoutUI() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.updateFullScreenButton() }
        updateFullScreenButton()
    }

    func toggleFullScreen() { window.toggleFullScreen(nil) }
    func focusChart() { window.makeFirstResponder(panes[activePane].chart) }
    private func updateFullScreenButton() {
        let fs = window.styleMask.contains(.fullScreen)
        fullScreenButton?.title = fs ? "退出全屏" : "全屏看盘"
        fullScreenButton?.attributedTitle = NSAttributedString(string: fs ? "退出全屏" : "全屏看盘", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
    }
    @objc private func fullScreenClicked() { window.toggleFullScreen(nil) }

    /// 响应窗口大小 / 全屏：侧栏与右栏固定宽，图表吃掉剩余空间。
    private func layoutUI() {
        guard topBar != nil else { return }
        let W = root.bounds.width, H = root.bounds.height
        guard W > 10, H > 10 else { return }
        topBar.frame = NSRect(x: 0, y: 0, width: W, height: 50)
        sidePanel.frame = NSRect(x: 0, y: 50, width: 170, height: H - 110)
        rightPanel.frame = NSRect(x: W - 240, y: 50, width: 240, height: H - 110)
        let drawerH: CGFloat = tradeOpen ? 200 : 0
        layoutPanes(NSRect(x: 170, y: 50, width: W - 410, height: H - 110 - drawerH))
        bottomBar.frame = NSRect(x: 0, y: H - 60, width: W, height: 60)
        if tradeDrawer != nil {
            let dw = W - 410
            tradeDrawer.isHidden = !tradeOpen
            tradeDrawer.frame = NSRect(x: 170, y: H - 60 - 200, width: dw, height: 200)
            accountLabel.frame = NSRect(x: 512, y: 22, width: max(120, dw - 660), height: 30)
            logScroll.frame = NSRect(x: 512, y: 58, width: max(160, dw - 524), height: 130)
            resetButton.frame = NSRect(x: dw - 64, y: 6, width: 52, height: 18)
            reviewButton.frame = NSRect(x: dw - 128, y: 6, width: 58, height: 18)
            tradeToggleButton.title = tradeOpen ? "收起交易" : "交易面板"
        }
        watchNote.frame = NSRect(x: 14, y: H - 110 - 80, width: 142, height: 72)
        hintLabel.frame = NSRect(x: W - 540, y: 14, width: 520, height: 16)
        bookLabel.frame = NSRect(x: 16, y: 456, width: 208, height: max(80, H - 110 - 456 - 8))
        let base = W - 580
        for (i, tf) in INTERVALS.enumerated() {
            intervalButtons[tf]?.frame = NSRect(x: base + CGFloat(i) * 39, y: 13, width: 36, height: 24)
        }
        for (i, t) in ["MA", "BOLL", "缠论", "SMC"].enumerated() {
            indicatorButtons[t]?.frame = NSRect(x: base + 290 + CGFloat(i) * 46, y: 13, width: 44, height: 24)
        }
        zoomOutBtn.frame = NSRect(x: base + 484, y: 13, width: 24, height: 24)
        zoomInBtn.frame = NSRect(x: base + 510, y: 13, width: 24, height: 24)
        zoomResetBtn.frame = NSRect(x: base + 536, y: 13, width: 24, height: 24)
        for p in panes where !p.chart.isHidden { p.chart.needsDisplay = true }
        updateFullScreenButton()
    }

    private func makeButton(_ title: String, _ tip: String, _ action: Selector, width: CGFloat = 36) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false; b.focusRingType = .none; b.wantsLayer = true
        b.layer?.cornerRadius = 6; b.layer?.borderWidth = 0.7
        b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.055).cgColor
        b.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        b.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.78)])
        b.toolTip = tip
        return b
    }
    private func style(_ b: NSButton, on: Bool, accent: NSColor = ACCENT) {
        b.layer?.backgroundColor = (on ? accent.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.055)).cgColor
        b.layer?.borderColor = (on ? accent.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.08)).cgColor
        b.attributedTitle = NSAttributedString(string: b.title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: on ? .bold : .semibold), .foregroundColor: on ? NSColor.white : NSColor.white.withAlphaComponent(0.65)])
    }
    private func card(_ frame: NSRect) -> NSView {
        let v = NSView(frame: frame)
        v.wantsLayer = true
        v.layer?.cornerRadius = 9
        v.layer?.backgroundColor = PANEL.withAlphaComponent(0.85).cgColor
        v.layer?.borderWidth = 0.7
        v.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        root.addSubview(v)
        return v
    }
    private func heading(_ text: String, _ x: CGFloat, _ y: CGFloat, color: NSColor = ACCENT) {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        l.textColor = color
        l.frame = NSRect(x: x, y: y, width: 200, height: 14)
        root.addSubview(l)
    }

    private func buildUI() {
        // 顶栏
        let top = FlippedView(frame: NSRect(x: 0, y: 0, width: 1240, height: 50))
        top.wantsLayer = true; top.layer?.backgroundColor = PANEL.withAlphaComponent(0.8).cgColor
        root.addSubview(top); topBar = top
        let title = NSTextField(labelWithString: "NotchTrade")
        title.font = NSFont.systemFont(ofSize: 15, weight: .bold); title.textColor = .white
        title.frame = NSRect(x: 18, y: 14, width: 110, height: 20); top.addSubview(title)
        let sub = NSTextField(labelWithString: "看盘终端")
        sub.font = NSFont.systemFont(ofSize: 9, weight: .medium); sub.textColor = MUTED
        sub.frame = NSRect(x: 120, y: 18, width: 60, height: 14); top.addSubview(sub)
        symbolLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold); symbolLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        symbolLabel.frame = NSRect(x: 192, y: 9, width: 90, height: 16); top.addSubview(symbolLabel)
        priceLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 21, weight: .bold); priceLabel.textColor = .white
        priceLabel.frame = NSRect(x: 192, y: 22, width: 180, height: 26); top.addSubview(priceLabel)
        changeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        changeLabel.frame = NSRect(x: 374, y: 21, width: 90, height: 18); top.addSubview(changeLabel)
        hlLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular); hlLabel.textColor = MUTED
        hlLabel.frame = NSRect(x: 466, y: 24, width: 190, height: 14); top.addSubview(hlLabel)
        for (i, tf) in INTERVALS.enumerated() {
            let b = makeButton(tf, "切换周期 \(tf)", #selector(intervalClicked(_:)))
            b.tag = i; b.frame = NSRect(x: 660 + CGFloat(i) * 39, y: 13, width: 36, height: 24)
            top.addSubview(b); intervalButtons[tf] = b
        }
        for (i, t) in ["MA", "BOLL", "缠论", "SMC"].enumerated() {
            let b = makeButton(t, t == "MA" ? "均线 MA5/MA20" : (t == "BOLL" ? "布林带" : (t == "缠论" ? "缠论笔/中枢/线段" : "SMC OB/FVG")), #selector(indicatorClicked(_:)), width: 44)
            b.tag = i; b.frame = NSRect(x: 950 + CGFloat(i) * 46, y: 13, width: 44, height: 24)
            top.addSubview(b); indicatorButtons[t] = b
        }
        zoomOutBtn = makeButton("−", "缩小 K 线", #selector(zoomOutClicked), width: 24)
        zoomOutBtn.frame = NSRect(x: 1144, y: 13, width: 24, height: 24); top.addSubview(zoomOutBtn)
        zoomInBtn = makeButton("+", "放大 K 线", #selector(zoomInClicked), width: 24)
        zoomInBtn.frame = NSRect(x: 1170, y: 13, width: 24, height: 24); top.addSubview(zoomInBtn)
        zoomResetBtn = makeButton("⟲", "复位图表（双击也可）", #selector(zoomResetClicked), width: 24)
        zoomResetBtn.frame = NSRect(x: 1196, y: 13, width: 24, height: 24); top.addSubview(zoomResetBtn)

        // 左侧自选
        let side = FlippedView(frame: NSRect(x: 0, y: 50, width: 170, height: 690))
        side.wantsLayer = true; side.layer?.backgroundColor = PANEL.withAlphaComponent(0.55).cgColor
        root.addSubview(side); sidePanel = side
        let wl = NSTextField(labelWithString: "自选 / WATCHLIST")
        wl.font = NSFont.systemFont(ofSize: 9, weight: .bold); wl.textColor = MUTED
        wl.frame = NSRect(x: 12, y: 10, width: 96, height: 14); side.addSubview(wl)
        watchGroupPopup = NSPopUpButton(frame: NSRect(x: 107, y: 5, width: 57, height: 22), pullsDown: false)
        watchGroupPopup.addItems(withTitles: ["全部", "主流", "黄金"])
        watchGroupPopup.controlSize = .small
        watchGroupPopup.font = NSFont.systemFont(ofSize: 9, weight: .medium)
        watchGroupPopup.target = self
        watchGroupPopup.action = #selector(watchGroupChanged)
        watchGroupPopup.toolTip = "自选分组：全部 / 主流（BTC/ETH/SOL/BNB/XRP）/ 黄金"
        side.addSubview(watchGroupPopup)
        let tightWatch = SYMBOLS.count > 6
        let watchH: CGFloat = tightWatch ? 42 : 48
        let watchGap: CGFloat = tightWatch ? 44 : 54
        for (i, sym) in SYMBOLS.enumerated() {
            let c = WatchCellView(symbol: sym)
            c.frame = NSRect(x: 8, y: 34 + CGFloat(i) * watchGap, width: 154, height: watchH)
            c.onSelect = { [weak self] in self?.selectSymbol(sym) }
            side.addSubview(c); cells[sym] = c
        }
        applyWatchGroup()
        // 全屏按钮
        let fs = makeButton("全屏看盘", "占满整个桌面（隐藏菜单栏和 Dock）；再次点击退出；⌃⌘F", #selector(fullScreenClicked), width: 154)
        fs.frame = NSRect(x: 8, y: 366, width: 154, height: 30)
        fs.layer?.cornerRadius = 8
        side.addSubview(fs); fullScreenButton = fs
        updateFullScreenButton()
        let tb = makeButton("收起交易", "展开/收起底部纸面交易面板", #selector(tradeToggleClicked), width: 154)
        tb.frame = NSRect(x: 8, y: 402, width: 154, height: 28)
        tb.layer?.cornerRadius = 8
        side.addSubview(tb); tradeToggleButton = tb
        layoutButton = makeButton("布局：1 图", "切换 1 / 2 / 4 图布局（快捷键 L）", #selector(layoutClicked), width: 154)
        layoutButton.frame = NSRect(x: 8, y: 436, width: 154, height: 26); layoutButton.layer?.cornerRadius = 8
        side.addSubview(layoutButton)
        drawButton = makeButton("画线：关", "画线：关 → 水平线 → 趋势线（快捷键 D；Esc 取消）", #selector(drawToolClicked), width: 154)
        drawButton.frame = NSRect(x: 8, y: 466, width: 154, height: 26); drawButton.layer?.cornerRadius = 8
        side.addSubview(drawButton)
        clearDrawButton = makeButton("清除画线", "清除当前图表的画线（快捷键 C）", #selector(clearDrawingsClicked), width: 154)
        clearDrawButton.frame = NSRect(x: 8, y: 496, width: 154, height: 24); clearDrawButton.layer?.cornerRadius = 8
        side.addSubview(clearDrawButton)
        alertButton = makeButton("告警", "价格到价 / 接近强平 / R1 / SMC 回踩 / 盘口墙提醒", #selector(alertsClicked), width: 48)
        alertButton.frame = NSRect(x: 8, y: 526, width: 48, height: 24); alertButton.layer?.cornerRadius = 8
        side.addSubview(alertButton)
        indicatorButton = makeButton("指标", "RSI / MACD / 潮汐 Tide / 裸K结构", #selector(indicatorMenuClicked), width: 48)
        indicatorButton.frame = NSRect(x: 60, y: 526, width: 48, height: 24); indicatorButton.layer?.cornerRadius = 8
        side.addSubview(indicatorButton)
        heatmapButton = makeButton("热图", "BTC 盘口深度热力图（现货挂单墙）", #selector(heatmapClicked), width: 50)
        heatmapButton.frame = NSRect(x: 112, y: 526, width: 50, height: 24); heatmapButton.layer?.cornerRadius = 8
        side.addSubview(heatmapButton)
        let note = NSTextField(wrappingLabelWithString: "行情：Binance 公共 API\n刷新：约 4 秒\n\n看盘 / 研究 / 纸面\n不接 API key，不下单\n不碰资金")
        note.font = NSFont.systemFont(ofSize: 9, weight: .regular); note.textColor = MUTED
        note.frame = NSRect(x: 14, y: 610, width: 142, height: 72); side.addSubview(note)
        watchNote = note

        // 图表（各 WorkspacePane 的 chart 已在 init 中加入 root，由 layoutPanes 排版）
        // 右侧面板
        let right = FlippedView(frame: NSRect(x: 1000, y: 50, width: 240, height: 690))
        right.wantsLayer = true; right.layer?.backgroundColor = PANEL.withAlphaComponent(0.55).cgColor
        root.addSubview(right); rightPanel = right

        func heading(_ text: String, _ x: CGFloat, _ y: CGFloat, color: NSColor = ACCENT) {
            let l = NSTextField(labelWithString: text)
            l.font = NSFont.systemFont(ofSize: 10, weight: .bold)
            l.textColor = color
            l.frame = NSRect(x: x, y: y, width: 200, height: 14)
            right.addSubview(l)
        }
        heading("R1 纸面", 16, 14)
        let r1lb = makeButton("账本", "查看 A0/A1 研究与 NotchTrade 纸面执行的统一前向账本", #selector(r1LedgerClicked), width: 42)
        r1lb.frame = NSRect(x: 144, y: 10, width: 42, height: 20)
        r1lb.layer?.cornerRadius = 6
        right.addSubview(r1lb)
        r1LedgerButton = r1lb
        let r1lab = makeButton("回测", "R1 策略实验室：历史 1m K 线回测 A0 / A1* / A2* / A3*", #selector(r1LabClicked), width: 42)
        r1lab.frame = NSRect(x: 190, y: 10, width: 42, height: 20)
        r1lab.layer?.cornerRadius = 6
        right.addSubview(r1lab)
        r1LabButton = r1lab
        r1Label.font = NSFont.systemFont(ofSize: 10, weight: .regular); r1Label.textColor = NSColor.white.withAlphaComponent(0.78)
        r1Label.maximumNumberOfLines = 8; r1Label.frame = NSRect(x: 16, y: 34, width: 208, height: 112)
        fit(r1Label); right.addSubview(r1Label)

        heading("缠论 / SMC", 16, 156)
        chanLabel.font = NSFont.systemFont(ofSize: 9.8, weight: .regular); chanLabel.textColor = NSColor.white.withAlphaComponent(0.78)
        chanLabel.maximumNumberOfLines = 14; chanLabel.frame = NSRect(x: 16, y: 176, width: 208, height: 252)
        fit(chanLabel); right.addSubview(chanLabel)

        heading("盘口 TOP 5", 16, 436)
        bookLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular); bookLabel.textColor = NSColor.white.withAlphaComponent(0.78)
        bookLabel.maximumNumberOfLines = 14; bookLabel.frame = NSRect(x: 16, y: 456, width: 208, height: 190)
        fit(bookLabel); right.addSubview(bookLabel)

        // 底部状态
        let bottom = FlippedView(frame: NSRect(x: 0, y: 740, width: 1240, height: 60))
        bottom.wantsLayer = true; bottom.layer?.backgroundColor = PANEL.withAlphaComponent(0.7).cgColor
        root.addSubview(bottom); bottomBar = bottom
        let st = NSTextField(labelWithString: "NotchTrade v1 · 数据来自 Binance 公共 API · 只读看盘 · 不构成投资建议")
        st.font = NSFont.systemFont(ofSize: 9.5); st.textColor = MUTED
        st.frame = NSRect(x: 18, y: 14, width: 620, height: 16); bottom.addSubview(st)
        let hint = NSTextField(labelWithString: "滚轮缩放 · 拖动平移 · 双击复位 · 鼠标十字线看 OHLC")
        hint.font = NSFont.systemFont(ofSize: 9.5); hint.textColor = MUTED
        hint.frame = NSRect(x: 700, y: 14, width: 520, height: 16); hint.alignment = .right; bottom.addSubview(hint)
        hintLabel = hint

        buildTradeDrawer()
        // 初始选中
        selectSymbol("BTCUSDT", initial: true)
        refreshIndicators()
        refreshTradeUI()
    }

    @objc private func watchGroupChanged() {
        watchGroup = ["all", "major", "gold"][max(0, min(2, watchGroupPopup.indexOfSelectedItem))]
        applyWatchGroup()
    }
    private func applyWatchGroup() {
        let visible: [String]
        switch watchGroup {
        case "major": visible = ["BTCUSDT", "ETHUSDT", "SOLUSDT", "BNBUSDT", "XRPUSDT"]
        case "gold": visible = ["PAXGUSDT"]
        default: visible = SYMBOLS
        }
        for sym in SYMBOLS {
            guard let c = cells[sym] else { continue }
            if let idx = visible.firstIndex(of: sym) {
                c.isHidden = false
                c.frame = NSRect(x: 8, y: 34 + CGFloat(idx) * 44, width: 154, height: 42)
                c.selected = (sym == symbol)
                c.needsDisplay = true
            } else {
                c.isHidden = true
            }
        }
    }

    private func fit(_ label: NSTextField) {
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.usesSingleLineMode = false
        label.lineBreakMode = .byWordWrapping
    }

    // MARK: - 纸面交易面板
    private func makeField(_ placeholder: String) -> NSTextField {
        let f = NSTextField()
        f.placeholderString = placeholder
        f.isBordered = false
        f.drawsBackground = true
        f.backgroundColor = NSColor.white.withAlphaComponent(0.065)
        f.textColor = .white
        f.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        f.focusRingType = .none
        f.wantsLayer = true
        f.layer?.cornerRadius = 5
        f.delegate = self
        return f
    }
    private func smallLabel(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 14, _ size: CGFloat = 9) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = NSFont.systemFont(ofSize: size, weight: .regular)
        l.textColor = NSColor.white.withAlphaComponent(0.5)
        l.frame = NSRect(x: x, y: y, width: w, height: h)
        return l
    }

    private func buildTradeDrawer() {
        let d = FlippedView(frame: NSRect(x: 170, y: 540, width: 830, height: 200))
        d.wantsLayer = true
        d.layer?.backgroundColor = PANEL2.withAlphaComponent(0.93).cgColor
        d.layer?.cornerRadius = 8
        d.layer?.borderWidth = 0.8
        d.layer?.borderColor = NSColor.white.withAlphaComponent(0.09).cgColor
        root.addSubview(d); tradeDrawer = d

        // 左列：下单
        let t = NSTextField(labelWithString: "纸面下单")
        t.font = NSFont.systemFont(ofSize: 10, weight: .bold); t.textColor = .white
        t.frame = NSRect(x: 12, y: 7, width: 100, height: 14); d.addSubview(t)
        ticketSummary.font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular)
        ticketSummary.textColor = MUTED; ticketSummary.alignment = .right
        ticketSummary.frame = NSRect(x: 96, y: 7, width: 126, height: 14); d.addSubview(ticketSummary)

        for (i, pair) in [("long", "做多"), ("short", "做空")].enumerated() {
            let b = makeButton(pair.1, pair.0 == "long" ? "纸面做多" : "纸面做空", #selector(sideClicked(_:)), width: 54)
            b.tag = i; b.frame = NSRect(x: 12 + CGFloat(i) * 58, y: 26, width: 54, height: 22)
            d.addSubview(b); sideButtons[pair.0] = b
        }
        let nLab = smallLabel("名义", 120, 30, 28); d.addSubview(nLab)
        sizeField.placeholderString = "100"
        sizeField.stringValue = "100"
        sizeField.frame = NSRect(x: 152, y: 26, width: 70, height: 22)
        d.addSubview(sizeField)
        let uLab = smallLabel("U", 224, 30, 12); d.addSubview(uLab)

        let lLab = smallLabel("杠杆", 12, 58, 28); d.addSubview(lLab)
        levField.placeholderString = "1"
        levField.stringValue = "1"
        levField.frame = NSRect(x: 42, y: 54, width: 38, height: 22)
        d.addSubview(levField)
        let xLab = smallLabel("x", 84, 58, 10); d.addSubview(xLab)
        for (i, lev) in [1.0, 10.0, 50.0, 130.0].enumerated() {
            let w: CGFloat = lev >= 100 ? 30 : (lev >= 50 ? 26 : 24)
            let b = makeButton("\(Int(lev))x", "纸面杠杆 \(Int(lev))x（最高 130x）", #selector(levClicked(_:)), width: w)
            b.tag = i; b.frame = NSRect(x: 98 + CGFloat(i) * 32, y: 54, width: w, height: 22)
            d.addSubview(b); levButtons[lev] = b
        }
        slField.placeholderString = "止损价（可选）"; slField.frame = NSRect(x: 12, y: 84, width: 100, height: 22); d.addSubview(slField)
        tpField.placeholderString = "止盈价（可选）"; tpField.frame = NSRect(x: 118, y: 84, width: 104, height: 22); d.addSubview(tpField)

        openButton = makeButton("纸面开多", "按当前价纸面开仓；5bps/边，不接交易所", #selector(openOrderClicked), width: 210)
        openButton.frame = NSRect(x: 12, y: 112, width: 210, height: 27); d.addSubview(openButton)
        r1TradeButton = makeButton("R1 无信号", "R1 信号出现时可一键纸面开多", #selector(r1TradeClicked), width: 210)
        r1TradeButton.frame = NSRect(x: 12, y: 144, width: 210, height: 26); d.addSubview(r1TradeButton)
        ticketMsg.font = NSFont.systemFont(ofSize: 8.4, weight: .medium)
        ticketMsg.textColor = NSColor.white.withAlphaComponent(0.55)
        ticketMsg.lineBreakMode = .byTruncatingTail
        ticketMsg.frame = NSRect(x: 12, y: 175, width: 212, height: 15); d.addSubview(ticketMsg)

        // 中列：持仓
        let pTitle = NSTextField(labelWithString: "持仓")
        pTitle.font = NSFont.systemFont(ofSize: 10, weight: .bold); pTitle.textColor = .white
        pTitle.frame = NSRect(x: 250, y: 7, width: 40, height: 14); d.addSubview(pTitle)
        positionsCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        positionsCountLabel.textColor = MUTED
        positionsCountLabel.frame = NSRect(x: 290, y: 8, width: 80, height: 14); d.addSubview(positionsCountLabel)
        positionsScroll.frame = NSRect(x: 250, y: 28, width: 250, height: 160)
        positionsScroll.drawsBackground = false
        positionsScroll.hasVerticalScroller = true
        positionsScroll.autohidesScrollers = true
        positionsScroll.borderType = .noBorder
        positionsDoc.frame = NSRect(x: 0, y: 0, width: 236, height: 1)
        positionsScroll.documentView = positionsDoc
        d.addSubview(positionsScroll)
        positionsEmpty.font = NSFont.systemFont(ofSize: 9.5, weight: .regular)
        positionsEmpty.textColor = NSColor.white.withAlphaComponent(0.34)
        positionsEmpty.frame = NSRect(x: 262, y: 70, width: 180, height: 16)
        d.addSubview(positionsEmpty)

        // 右列：账户 + 交易记录
        let aTitle = NSTextField(labelWithString: "纸面账户")
        aTitle.font = NSFont.systemFont(ofSize: 10, weight: .bold); aTitle.textColor = .white
        aTitle.frame = NSRect(x: 512, y: 7, width: 80, height: 14); d.addSubview(aTitle)
        accountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .regular)
        accountLabel.textColor = NSColor.white.withAlphaComponent(0.74)
        accountLabel.frame = NSRect(x: 512, y: 22, width: 250, height: 30)
        fit(accountLabel); d.addSubview(accountLabel)
        reviewButton = makeButton("复盘", "打开交易复盘：净值曲线、回撤、盈亏比、分来源/品种/杠杆统计与风控设置", #selector(reviewClicked), width: 58)
        reviewButton.frame = NSRect(x: 702, y: 6, width: 58, height: 18); d.addSubview(reviewButton)
        resetButton = makeButton("重置", "重置纸面账户（清空模拟持仓与记录）", #selector(resetAccountClicked), width: 52)
        resetButton.frame = NSRect(x: 766, y: 6, width: 52, height: 18); d.addSubview(resetButton)
        logScroll.frame = NSRect(x: 512, y: 58, width: 306, height: 130)
        logScroll.drawsBackground = false
        logScroll.hasVerticalScroller = true
        logScroll.autohidesScrollers = true
        logScroll.borderType = .noBorder
        logText.isEditable = false
        logText.isSelectable = true
        logText.drawsBackground = false
        logText.textColor = NSColor.white.withAlphaComponent(0.68)
        logText.font = NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .regular)
        logText.textContainerInset = NSSize(width: 4, height: 4)
        logText.isHorizontallyResizable = false
        logText.isVerticallyResizable = true
        logText.autoresizingMask = [.width]
        logText.textContainer?.widthTracksTextView = true
        logText.frame = NSRect(x: 0, y: 0, width: 300, height: 130)
        logScroll.documentView = logText
        d.addSubview(logScroll)

        updateOrderControls()
        updateR1Button()
    }

    @objc private func tradeToggleClicked() {
        tradeOpen.toggle()
        tradeDrawer.isHidden = !tradeOpen
        layoutUI()
        tradeToggleButton.title = tradeOpen ? "收起交易" : "交易面板"
        tradeToggleButton.attributedTitle = NSAttributedString(string: tradeToggleButton.title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        chart.needsDisplay = true
    }
    @objc private func sideClicked(_ sender: NSButton) {
        orderSide = sender.tag == 0 ? "long" : "short"
        updateOrderControls()
    }
    @objc private func levClicked(_ sender: NSButton) {
        orderLeverage = [1.0, 10.0, 50.0, 130.0][max(0, min(3, sender.tag))]
        levField.stringValue = orderLeverage == floor(orderLeverage) ? "\(Int(orderLeverage))" : String(format: "%.1f", orderLeverage)
        updateOrderControls()
    }
    func controlTextDidChange(_ obj: Notification) { updateOrderSummary() }

    private func updateOrderControls() {
        if let v = Double(levField.stringValue.trimmingCharacters(in: .whitespaces)), v >= 1, v <= 130 { orderLeverage = v }
        for (side, b) in sideButtons { style(b, on: orderSide == side, accent: side == "long" ? UP : DOWN) }
        for (lev, b) in levButtons { style(b, on: abs(lev - orderLeverage) < 0.001) }
        let isLong = orderSide == "long"
        openButton.title = isLong ? "纸面开多" : "纸面开空"
        style(openButton, on: true, accent: isLong ? UP : DOWN)
        updateOrderSummary()
    }
    private func updateOrderSummary() {
        let n = Double(sizeField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        let lev = max(1, min(130, Double(levField.stringValue.trimmingCharacters(in: .whitespaces)) ?? orderLeverage))
        let fee = n * PaperEngine.shared.feeRate
        ticketSummary.stringValue = String(format: "保证金 %.2f · 手续费 %.2f", n / lev, fee)
    }
    private func orderPrice() -> Double {
        latestPrices[symbol] ?? bars.last?.close ?? tickers[symbol]?.price ?? 0
    }
    private func parseOptionalPrice(_ f: NSTextField) -> (Double?, Bool) {
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return (nil, true) }
        guard let v = Double(s), v.isFinite, v > 0 else { return (nil, false) }
        return (v, true)
    }
    private func setTicketMsg(_ s: String, ok: Bool = true) {
        ticketMsg.stringValue = s
        ticketMsg.textColor = ok ? NSColor.white.withAlphaComponent(0.58) : GOLD
    }
    @objc private func openOrderClicked() {
        // 防止双触发 / 连点：同一次按键/点击序列只允许开一单
        let now = Date().timeIntervalSince1970
        guard now - lastOpenAttempt > 0.35 else { return }
        lastOpenAttempt = now
        let raw = sizeField.stringValue.trimmingCharacters(in: .whitespaces)
        guard let n = Double(raw), n > 0 else { setTicketMsg("名义金额格式不对", ok: false); return }
        let (sl, slOK) = parseOptionalPrice(slField)
        let (tp, tpOK) = parseOptionalPrice(tpField)
        guard slOK, tpOK else { setTicketMsg("止损/止盈价格格式不对", ok: false); return }
        let levRaw = levField.stringValue.trimmingCharacters(in: .whitespaces)
        guard let lev = Double(levRaw), lev >= 1, lev <= 130 else { setTicketMsg("杠杆范围 1x–130x", ok: false); return }
        orderLeverage = lev
        let px = orderPrice()
        let res = PaperEngine.shared.open(symbol: symbol, side: orderSide, notional: n, leverage: lev, price: px, source: "manual", stopLoss: sl, takeProfit: tp, autoCloseAt: nil, r1Key: nil)
        setTicketMsg(res.1, ok: res.0)
        if res.0 { slField.stringValue = ""; tpField.stringValue = ""; refreshTradeUI() }
    }
    @objc private func r1TradeClicked() {
        guard let h = r1Signals.first else { setTicketMsg("当前没有 R1 信号", ok: false); return }
        let key = "\(h.0)|\(r1SignalBucket)"
        guard let px = latestPrices[h.0], px > 0 else { setTicketMsg("R1 标的价格还没准备好", ok: false); return }
        let hold = Double(ProcessInfo.processInfo.environment["NOTCHTRADE_R1_HOLD"] ?? "") ?? 7200
        let res = PaperEngine.shared.open(symbol: h.0, side: "long", notional: 20, leverage: 1, price: px, source: "R1", stopLoss: nil, takeProfit: nil, autoCloseAt: Date().timeIntervalSince1970 + hold, r1Key: key)
        setTicketMsg(res.1, ok: res.0)
        if res.0 { refreshTradeUI() }
    }
    @objc private func closePositionClicked(_ id: Int) {
        guard let p = PaperEngine.shared.state.positions.first(where: { $0.id == id }) else { return }
        guard let px = latestPrices[p.symbol], px > 0 else { setTicketMsg("没有现价，暂时无法平仓", ok: false); return }
        if let t = PaperEngine.shared.close(id: id, price: px, reason: "手动平仓") {
            setTicketMsg(String(format: "已平仓 %@ %+.2f USDT", NAMES[p.symbol] ?? p.symbol, t.pnl))
            refreshTradeUI()
        }
    }
    @objc private func indicatorMenuClicked() {
        let menu = NSMenu()
        let opts: [(String, String, Bool)] = [("PA", "裸K结构 HH/HL/LH/LL · BOS/CHoCH", chart.showPA), ("OB", "盘口辅助（BTC 买/卖墙 + 失衡）", chart.showOB), ("RSI", "RSI (14)", chart.showRSI), ("MACD", "MACD (12,26,9)", chart.showMACD), ("TIDE", "潮汐 Tide（实验）", chart.showTide), ("ATR", "ATR (14)", chart.showATR)]
        for (key, title, on) in opts {
            let item = NSMenuItem(title: title, action: #selector(indicatorMenuPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let off = NSMenuItem(title: "全部关闭", action: #selector(indicatorAllOff), keyEquivalent: "")
        off.target = self
        menu.addItem(off)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: indicatorButton.bounds.height + 4), in: indicatorButton)
    }
    private func toggleIndicator(_ key: String) {
        for p in panes {
            switch key {
            case "PA": p.chart.showPA.toggle()
            case "OB": p.chart.showOB.toggle()
            case "RSI": p.chart.showRSI.toggle()
            case "MACD": p.chart.showMACD.toggle()
            case "TIDE": p.chart.showTide.toggle()
            case "ATR": p.chart.showATR.toggle()
            default: break
            }
            p.chart.needsDisplay = true
        }
    }
    @objc private func indicatorMenuPicked(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        toggleIndicator(key)
    }
    @objc private func indicatorAllOff() {
        for p in panes { p.chart.showPA = false; p.chart.showOB = false; p.chart.showRSI = false; p.chart.showMACD = false; p.chart.showTide = false; p.chart.showATR = false; p.chart.needsDisplay = true }
    }
    @objc private func heatmapClicked() {
        if heatmapWC == nil { heatmapWC = DepthHeatmapWindowController() }
        heatmapWC?.show()
    }
    @objc private func r1LabClicked() {
        if r1LabWC == nil { r1LabWC = R1LabWindowController() }
        r1LabWC?.show()
    }
    @objc private func r1LedgerClicked() {
        if r1LedgerWC == nil { r1LedgerWC = R1LedgerWindowController() }
        if let w = r1LedgerWC {
            w.reload()
            w.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    @objc private func alertsClicked() {
        if alertWC == nil { alertWC = AlertWindowController() }
        if let a = alertWC {
            a.reload()
            a.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    @objc private func reviewClicked() {
        if reviewWC == nil {
            reviewWC = ReviewWindowController(priceProvider: { [weak self] in self?.latestPrices ?? [:] })
        }
        if let r = reviewWC {
            r.reload()
            r.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    @objc private func resetAccountClicked() {
        let a = NSAlert()
        a.messageText = "重置纸面账户？"
        a.informativeText = "会清空模拟余额、持仓和交易记录，恢复为 10,000 USDT；不会影响任何真实账户。"
        a.addButton(withTitle: "重置")
        a.addButton(withTitle: "取消")
        if a.runModal() == .alertFirstButtonReturn {
            PaperEngine.shared.reset()
            setTicketMsg("纸面账户已重置为 10,000 USDT")
            refreshTradeUI()
        }
    }

    @objc private func paperTick() {
        guard tradeDrawer != nil else { return }
        _ = PaperEngine.shared.tick(prices: latestPrices)
        refreshTradeUI()
    }

    private func refreshTradeUI() {
        guard tradeDrawer != nil else { return }
        let pe = PaperEngine.shared
        let eq = pe.equity(prices: latestPrices)
        let trades = pe.state.trades
        let wins = trades.filter { $0.netPnL > 0 }.count
        let realized = trades.reduce(0.0) { $0 + $1.netPnL }
        let wr = trades.isEmpty ? 0 : Double(wins) / Double(trades.count) * 100
        accountLabel.stringValue = String(format: "余额 %.2f · 净值 %.2f · 可用 %.2f\n已平 %d 笔 · 胜率 %.0f%% · 净盈亏 %+.2f", pe.state.balance, eq, pe.available, trades.count, wr, realized)

        let pos = pe.state.positions
        let ids = pos.map { $0.id }.sorted()
        if positionRows.keys.sorted() != ids { rebuildPositionRows() }
        for p in pos {
            let mark = latestPrices[p.symbol] ?? tickers[p.symbol]?.price
            positionRows[p.id]?.update(mark: mark)
        }
        positionsEmpty.isHidden = !pos.isEmpty
        positionsCountLabel.stringValue = pos.isEmpty ? "" : "\(pos.count) 笔 · 保证金 \(String(format: "%.2f", pe.marginUsed))"

        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "HH:mm"
        var lines: [String] = []
        for t in trades.suffix(10).reversed() {
            let side = t.side == "long" ? "多" : "空"
            let tag = t.source == "R1" ? "R1" : "纸"
            lines.append(String(format: "%@ %@ %@ %.0fU %@→%@ 净%+.2f 费%.2f %@", df.string(from: Date(timeIntervalSince1970: t.closedAt)), tag, NAMES[t.symbol] ?? t.symbol, t.notional, fmtPrice(t.entryPrice), fmtPrice(t.exitPrice), t.netPnL, t.fee, t.closeReason))
        }
        logText.string = lines.isEmpty ? "还没有已平仓交易。\n开一单纸面试试；所有成交只记录在本机。" : lines.joined(separator: "\n")
        updateR1Button()
        updateOrderSummary()
    }

    private func rebuildPositionRows() {
        for (_, r) in positionRows { r.removeFromSuperview() }
        positionRows.removeAll()
        let pos = PaperEngine.shared.state.positions
        for (i, p) in pos.enumerated() {
            let row = PaperPositionRow(position: p, mark: latestPrices[p.symbol] ?? tickers[p.symbol]?.price)
            row.frame = NSRect(x: 0, y: CGFloat(i) * 46, width: 236, height: 44)
            row.onClose = { [weak self] in self?.closePositionClicked(p.id) }
            positionsDoc.addSubview(row)
            positionRows[p.id] = row
        }
        positionsDoc.frame = NSRect(x: 0, y: 0, width: 236, height: max(1, CGFloat(pos.count) * 46))
        positionsScroll.hasVerticalScroller = pos.count > 3
    }

    private func updateR1Button() {
        guard r1TradeButton != nil else { return }
        var title = "R1 无信号 · 等待 15m ≤ −3%"
        var enabled = false
        if let h = r1Signals.first {
            let key = "\(h.0)|\(r1SignalBucket)"
            if PaperEngine.shared.hasOpenR1Position(key) {
                title = "R1 持仓中 · \(NAMES[h.0] ?? h.0)"
            } else if PaperEngine.shared.hasR1Key(key) {
                title = "R1 本信号已开仓"
            } else {
                title = "R1 一键开仓 \(NAMES[h.0] ?? h.0) 20U · 1x"
                enabled = true
            }
        }
        r1TradeButton.isEnabled = enabled
        r1TradeButton.alphaValue = enabled ? 1 : 0.55
        r1TradeButton.title = title
        r1TradeButton.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 9.2, weight: enabled ? .bold : .semibold), .foregroundColor: enabled ? NSColor.white : NSColor.white.withAlphaComponent(0.55)])
        r1TradeButton.layer?.backgroundColor = (enabled ? GOLD.withAlphaComponent(0.18) : NSColor.white.withAlphaComponent(0.05)).cgColor
        r1TradeButton.layer?.borderColor = (enabled ? GOLD.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.08)).cgColor
    }

    // MARK: 画线 / 快捷键
    @objc private func drawToolClicked() {
        switch chart.drawTool {
        case .none: chart.drawTool = .horizontal
        case .horizontal: chart.drawTool = .trend
        case .trend: chart.drawTool = .none
        }
        updateDrawButton()
    }
    @objc private func clearDrawingsClicked() {
        chart.drawings.removeAll()
        chart.pendingTrend = nil
        chart.drawTool = .none
        chart.needsDisplay = true
        updateDrawButton()
    }
    private func updateDrawButton() {
        guard drawButton != nil else { return }
        let title: String
        switch chart.drawTool {
        case .none: title = "画线：关"
        case .horizontal: title = "画线：水平"
        case .trend: title = "画线：趋势"
        }
        drawButton.title = title
        drawButton.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        drawButton.layer?.backgroundColor = (chart.drawTool == .none ? NSColor.white.withAlphaComponent(0.055) : GOLD.withAlphaComponent(0.18)).cgColor
        drawButton.layer?.borderColor = (chart.drawTool == .none ? NSColor.white.withAlphaComponent(0.08) : GOLD.withAlphaComponent(0.5)).cgColor
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.window.isKeyWindow else { return event }
            if self.window.firstResponder is NSTextView || self.window.firstResponder is NSTextField { return event }
            if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return event }
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if event.keyCode == 53 { // Esc
                for p in self.panes { p.chart.drawTool = .none; p.chart.pendingTrend = nil; p.chart.needsDisplay = true }
                self.updateDrawButton()
                return nil
            }
            if event.keyCode == 48 { // Tab: 下一个图
                self.activatePane((self.activePane + 1) % max(1, self.paneCount))
                return nil
            }
            if let n = Int(chars), n >= 1, n <= INTERVALS.count {
                self.setActiveInterval(INTERVALS[n - 1]); return nil
            }
            switch chars {
            case "l": self.layoutClicked(); return nil
            case "d": self.drawToolClicked(); return nil
            case "c": self.clearDrawingsClicked(); return nil
            case "h": self.heatmapClicked(); return nil
            case "a": self.toggleIndicator("ATR"); return nil
            case "b": self.toggleIndicator("OB"); return nil
            case "p": self.toggleIndicator("PA"); return nil
            case "r": self.toggleIndicator("RSI"); return nil
            case "m": self.toggleIndicator("MACD"); return nil
            case "g": self.toggleIndicator("TIDE"); return nil
            case "t": self.tradeToggleClicked(); return nil
            case "f": self.window.toggleFullScreen(nil); return nil
            case "+", "=": self.zoomInClicked(); return nil
            case "-": self.zoomOutClicked(); return nil
            default: return event
            }
        }
    }
    deinit {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        timer?.invalidate()
    }

    /// 从刘海面板带过来的当前币种/周期（若没有则保持现状）。
    func applyPendingWorkspace() {
        let ud = UserDefaults.standard
        let sym = ud.string(forKey: "notchtrade.pendingSymbol")
        let tf = ud.string(forKey: "notchtrade.pendingInterval")
        let wantHeatmap = ud.bool(forKey: "notchtrade.pendingHeatmap")
        ud.removeObject(forKey: "notchtrade.pendingSymbol")
        ud.removeObject(forKey: "notchtrade.pendingInterval")
        ud.removeObject(forKey: "notchtrade.pendingHeatmap")
        var changed = false
        if let tf = tf, INTERVALS.contains(tf), tf != interval {
            interval = tf
            chart.interval = tf
            chart.paneTitle = "\(NAMES[symbol] ?? symbol) · \(tf)"
            chart.resetZoom()
            for (k, b) in intervalButtons { style(b, on: k == interval) }
            changed = true
        }
        if let sym = sym, SYMBOLS.contains(sym) {
            selectSymbol(sym, initial: true)
            changed = true
        }
        if changed {
            loadKlines()
            refreshDepth()
            updateTop()
            updateChan(panes[activePane].analysis)
            updateDrawButton()
        }
        if wantHeatmap { self.heatmapClicked() }
    }

    // MARK: 告警触发与横幅
    private func checkAlerts() {
        let analyses: [(String, TradeAnalysis, Bool)] = (0..<min(paneCount, panes.count)).map { i in
            let p = panes[i]
            return (p.symbol, p.analysis, p.chart.showSMC)
        }
        let events = AlertEngine.shared.check(prices: latestPrices, positions: PaperEngine.shared.state.positions, analyses: analyses)
        publishAlerts(events)
    }
    private func publishAlerts(_ events: [AlertEvent]) {
        guard !events.isEmpty else { return }
        alertWC?.reload()
        if AlertEngine.shared.soundEnabled {
            if let s = NSSound(named: NSSound.Name("Glass")) { s.play() } else { NSSound.beep() }
        }
        // 系统通知：应用不在前台时也能看到（若系统允许）
        if let e = events.first {
            let n = NSUserNotification()
            n.title = e.title
            n.informativeText = e.message
            n.soundName = AlertEngine.shared.soundEnabled ? "Glass" : nil
            NSUserNotificationCenter.default.deliver(n)
        }
        alertQueue.append(contentsOf: events)
        if alertBanner == nil { showNextAlertBanner() }
    }
    private func showNextAlertBanner() {
        guard alertBanner == nil, !alertQueue.isEmpty else { return }
        let e = alertQueue.removeFirst()
        let w: CGFloat = 560, h: CGFloat = 42
        let b = FlippedView(frame: NSRect(x: max(8, (root.bounds.width - w) / 2), y: 58, width: w, height: h))
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(calibratedRed: 0.12, green: 0.105, blue: 0.06, alpha: 0.96).cgColor
        b.layer?.cornerRadius = 10
        b.layer?.borderWidth = 1
        b.layer?.borderColor = GOLD.withAlphaComponent(0.55).cgColor
        b.alphaValue = 0
        let dot = NSTextField(labelWithString: "●")
        dot.font = NSFont.systemFont(ofSize: 9, weight: .bold); dot.textColor = GOLD
        dot.frame = NSRect(x: 14, y: 13, width: 12, height: 14); b.addSubview(dot)
        let t = NSTextField(labelWithString: "\(e.title)  ·  \(e.message)")
        t.font = NSFont.systemFont(ofSize: 10.2, weight: .semibold)
        t.textColor = NSColor.white.withAlphaComponent(0.94)
        t.lineBreakMode = .byTruncatingTail
        t.frame = NSRect(x: 32, y: 12, width: w - 44, height: 18); b.addSubview(t)
        root.addSubview(b)
        alertBanner = b
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.16; b.animator().alphaValue = 1 }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.alertBanner === b else { return }
            NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.2; b.animator().alphaValue = 0 }, completionHandler: {
                b.removeFromSuperview()
                if self.alertBanner === b { self.alertBanner = nil }
                self.showNextAlertBanner()
            })
        }
        alertBannerWork?.cancel()
        alertBannerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
    }

    private func start() {
        loadKlines()
        refreshTickers()
        refreshDepth()
        refreshR1()
        let t = Timer(timeInterval: 4.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tTicker = 0; tR1 = 0
        installKeyMonitor()
        window.makeFirstResponder(panes[0].chart)
    }
    @objc private func tick() {
        for i in 0..<min(paneCount, panes.count) { loadKlines(paneIndex: i) }
        refreshDepth()
        paperTick()
        checkAlerts()
        tTicker += 1
        if tTicker >= 2 { tTicker = 0; refreshTickers() }
        tR1 += 1
        if tR1 >= 3 { tR1 = 0; refreshR1() }
    }

    // MARK: 多图工作区
    private func layoutPanes(_ area: NSRect) {
        let gap: CGFloat = 6
        for (i, p) in panes.enumerated() {
            let show = i < paneCount
            p.chart.isHidden = !show
            guard show else { continue }
            let f: NSRect
            if paneCount == 1 {
                f = area
            } else if paneCount == 2 {
                let w = (area.width - gap) / 2
                f = NSRect(x: area.minX + CGFloat(i) * (w + gap), y: area.minY, width: w, height: area.height)
            } else {
                let w = (area.width - gap) / 2
                let h = (area.height - gap) / 2
                let col = i % 2, row = i / 2
                f = NSRect(x: area.minX + CGFloat(col) * (w + gap), y: area.minY + CGFloat(row) * (h + gap), width: w, height: h)
            }
            p.chart.frame = f
            p.chart.showsPaneTitle = paneCount > 1
            p.chart.showsActiveBorder = paneCount > 1
            p.chart.isActive = i == activePane
            p.chart.needsDisplay = true
        }
    }

    private func activatePane(_ i: Int) {
        guard i >= 0, i < paneCount, i != activePane else { return }
        activePane = i
        for (j, p) in panes.enumerated() { p.chart.isActive = j == activePane; p.chart.needsDisplay = true }
        if panes[activePane].bars.isEmpty { loadKlines(paneIndex: activePane) }
        updateActivePaneUI()
        refreshDepth()
    }

    private func updateActivePaneUI() {
        for (s, c) in cells { c.selected = (s == symbol) }
        symbolLabel.stringValue = (NAMES[symbol] ?? symbol) + "/USDT"
        for (k, b) in intervalButtons { style(b, on: k == interval) }
        refreshIndicators()
        updateTop()
        updateChan(panes[activePane].analysis)
        updateDrawButton()
    }

    private func setPaneCount(_ n: Int) {
        guard [1, 2, 4].contains(n), n != paneCount else { return }
        paneCount = n
        if n > 1 {
            for i in 1..<n where panes[i].bars.isEmpty {
                let sym = SYMBOLS[i % SYMBOLS.count]
                let tf = interval
                panes[i].symbol = sym
                panes[i].interval = tf
                panes[i].chart.symbol = sym
                panes[i].chart.interval = tf
                panes[i].chart.paneTitle = "\(NAMES[sym] ?? sym) · \(tf)"
                loadKlines(paneIndex: i)
            }
        }
        if activePane >= n {
            activePane = n - 1
            updateActivePaneUI()
        }
        layoutButton.title = "布局：\(n) 图"
        layoutButton.attributedTitle = NSAttributedString(string: layoutButton.title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        layoutUI()
        for (j, p) in panes.enumerated() { p.chart.isActive = j == activePane; p.chart.needsDisplay = true }
        updateDrawButton()
    }
    @objc private func layoutClicked() {
        let next = paneCount == 1 ? 2 : (paneCount == 2 ? 4 : 1)
        setPaneCount(next)
    }

    private func selectSymbol(_ sym: String, initial: Bool = false) {
        symbol = sym
        for (s, c) in cells { c.selected = (s == sym) }
        symbolLabel.stringValue = (NAMES[sym] ?? sym) + "/USDT"
        chart.symbol = sym
        chart.paneTitle = "\(NAMES[sym] ?? sym) · \(interval)"
        chart.resetZoom()
        if !initial { loadKlines(); refreshDepth() }
    }
    @objc private func intervalClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < INTERVALS.count else { return }
        setActiveInterval(INTERVALS[sender.tag])
    }
    private func setActiveInterval(_ tf: String) {
        guard INTERVALS.contains(tf), tf != interval else { return }
        interval = tf
        chart.interval = tf
        chart.paneTitle = "\(NAMES[symbol] ?? symbol) · \(tf)"
        chart.resetZoom()
        for (k, b) in intervalButtons { style(b, on: k == interval) }
        loadKlines()
    }
    @objc private func indicatorClicked(_ sender: NSButton) {
        // 指标在所有图上同步开关，方便多图对比
        for p in panes {
            switch sender.tag {
            case 0: p.chart.showMA.toggle()
            case 1: p.chart.showBOLL.toggle()
            case 2: p.chart.showChan.toggle()
            default: p.chart.showSMC.toggle()
            }
            p.chart.needsDisplay = true
        }
        refreshIndicators()
    }
    private func refreshIndicators() {
        for (k, b) in intervalButtons { style(b, on: k == interval) }
        style(indicatorButtons["MA"]!, on: chart.showMA)
        style(indicatorButtons["BOLL"]!, on: chart.showBOLL)
        style(indicatorButtons["缠论"]!, on: chart.showChan)
        style(indicatorButtons["SMC"]!, on: chart.showSMC)
    }
    @objc private func zoomInClicked() { chart.zoomIn() }
    @objc private func zoomOutClicked() { chart.zoomOut() }
    @objc private func zoomResetClicked() { chart.resetZoom() }

    private func loadKlines(paneIndex: Int? = nil) {
        let idx = paneIndex ?? activePane
        guard idx >= 0, idx < panes.count else { return }
        let p = panes[idx]
        guard !p.busy else { return }
        p.busy = true
        p.seq += 1
        let seq = p.seq
        let sym = p.symbol, tf = p.interval
        DispatchQueue.global().async {
            let bars = MarketData.klines(symbol: sym, interval: tf, limit: 500)
            let analysis = ChanLite.analyze(bars)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                p.busy = false
                guard seq == p.seq, sym == p.symbol, tf == p.interval else { return }
                p.bars = bars
                p.analysis = analysis
                p.chart.bars = bars
                p.chart.analysis = analysis
                p.chart.symbol = sym
                p.chart.interval = tf
                p.chart.paneTitle = "\(NAMES[sym] ?? sym) · \(tf)"
                if let last = bars.last { self.latestPrices[sym] = last.close }
                if idx == self.activePane {
                    self.updateTop()
                    self.updateChan(analysis)
                }
                self.paperTick()
            }
        }
    }
    private func updateTop() {
        let t = tickers[symbol]
        if let last = bars.last {
            latestPrices[symbol] = last.close
            priceLabel.stringValue = "$" + fmtPrice(last.close)
            if let t = t { changeLabel.stringValue = String(format: "%+.2f%%", t.pct); changeLabel.textColor = t.pct >= 0 ? UP : DOWN; hlLabel.stringValue = "24h 高 \(fmtPrice(t.high))  低 \(fmtPrice(t.low))" }
            else { changeLabel.stringValue = "—"; changeLabel.textColor = MUTED }
        }
        _ = t
    }
    private func updateChan(_ a: TradeAnalysis) {
        let fmt: (Double) -> String = { fmtPrice($0) }
        var lines: [String] = []
        lines.append("\(NAMES[symbol] ?? symbol) · \(interval) · \(a.trend)")
        lines.append("中枢：" + (a.zhongshu.map { "\(fmt($0.low))–\(fmt($0.high))" } ?? "—"))
        lines.append("线段：" + (a.segment.map { "\($0.isUp ? "向上" : "向下")（简化，\($0.pens)笔）" } ?? "—"))
        lines.append("背驰：\(a.divergence) · 买点：\(a.buyPoint)")
        if a.obZones.isEmpty { lines.append("OB：—") }
        for z in a.obZones.prefix(2) {
            let name = z.kind == "bullOB" ? "看涨OB" : "看跌OB"
            lines.append("\(name) \(fmt(z.low))–\(fmt(z.high))" + (z.mitigated ? "（已回补）" : "（未回补）"))
        }
        if a.fvgZones.isEmpty { lines.append("FVG：—") }
        for z in a.fvgZones.prefix(2) {
            let name = z.kind == "bullFVG" ? "看涨FVG" : "看跌FVG"
            lines.append("\(name) \(fmt(z.low))–\(fmt(z.high))" + (z.mitigated ? "（已回补）" : "（未回补）"))
        }
        chanLabel.stringValue = lines.joined(separator: "\n")
    }
    private func refreshTickers() {
        let syms = SYMBOLS
        DispatchQueue.global().async {
            let ts = MarketData.tickers(syms)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.tickers = ts
                for s in syms {
                    self.cells[s]?.update(ts[s])
                    if let p = ts[s]?.price { self.latestPrices[s] = p }
                }
                self.updateTop()
                self.paperTick()
            }
        }
    }
    private func refreshDepth() {
        let sym = symbol
        DispatchQueue.global().async {
            let d = MarketData.depth(symbol: sym, limit: 5)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, sym == self.symbol else { return }
                var lines: [String] = []
                for (p, q) in d.asks.reversed() { lines.append(String(format: "卖  %-10.5g  %-8.4g", p, q)) }
                lines.append("──────────────")
                for (p, q) in d.bids { lines.append(String(format: "买  %-10.5g  %-8.4g", p, q)) }
                self.bookLabel.stringValue = lines.joined(separator: "\n")
            }
        }
    }
    private func refreshR1() {
        guard !r1Busy else { return }
        r1Busy = true
        let syms = ["BTCUSDT", "ETHUSDT", "SOLUSDT", "BNBUSDT", "XRPUSDT", "PAXGUSDT"]
        DispatchQueue.global().async {
            var hits: [(String, Double)] = []
            for s in syms {
                let b = MarketData.klines(symbol: s, interval: "15m", limit: 40)
                guard b.count > 17 else { continue }
                // 只用最后一根“已收盘”的 15m K 线，避免盘中提前触发；这样 entryTs 与 NotchStats 的下一分钟开盘对齐
                let lastClosed = b[b.count - 2]
                let r = log(lastClosed.close / b[b.count - 17].close)
                let threshold = Double(ProcessInfo.processInfo.environment["NOTCHTRADE_R1_THRESHOLD"] ?? "") ?? -0.03
                if r <= threshold { hits.append((s, r)) }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.r1Busy = false
                self.r1Signals = hits
                self.r1SignalBucket = Int(Date().timeIntervalSince1970 / 900)
                if let h = hits.first {
                    let bucket = Int(Date().timeIntervalSince1970 / 900)
                    if bucket != self.lastR1Bucket {
                        self.lastR1Bucket = bucket
                        self.r1Count += 1
                        let evs = AlertEngine.shared.checkR1(hits: hits, bucket: bucket)
                        if !evs.isEmpty { self.publishAlerts(evs) }
                    }
                    self.r1Last = String(format: "%@ 15m %.2f%%", NAMES[h.0] ?? h.0, h.1 * 100)
                    self.r1Label.stringValue = "⚠️ 信号：\(self.r1Last)\n规则：下一分钟开盘做多\n持有 120min · 5bps/边 · 无止损\n\n前向信号数（本次运行）：\(self.r1Count)\n只纸面，不下单"
                    self.r1Label.textColor = GOLD
                } else {
                    self.r1Label.stringValue = "状态：无信号\n规则：6 资产 15m ≤ −3% → 下一分钟开盘多\n持有 120min · 5bps/边 · 无止损\n\n前向信号数（本次运行）：\(self.r1Count)\n只纸面，不下单"
                    self.r1Label.textColor = NSColor.white.withAlphaComponent(0.78)
                }
                self.updateR1Button()
            }
        }
    }
}



// MARK: - App
final class TradeAppDelegate: NSObject, NSApplicationDelegate {
    var wc: TradeWindowController!
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        let fs = NSMenuItem(title: "进入 / 退出全屏", action: #selector(toggleFullScreenMenu), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.control, .command]
        fs.target = self
        appMenu.addItem(fs)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit NotchTrade", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        NSApp.mainMenu = mainMenu
        wc = TradeWindowController()
        wc.window.makeKeyAndOrderFront(nil)
        wc.focusChart()
        wc.applyPendingWorkspace()
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        wc?.applyPendingWorkspace()
        wc?.window.makeKeyAndOrderFront(nil)
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        wc?.applyPendingWorkspace()
    }
    @objc func toggleFullScreenMenu() { wc?.toggleFullScreen() }
}

let app = NSApplication.shared
let delegate = TradeAppDelegate()
app.delegate = delegate
app.run()
