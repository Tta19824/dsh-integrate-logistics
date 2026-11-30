import Foundation

/// 老版京东订单详情页（`https://details.jd.com/normal/item.action?orderid=…&PassKey=…`）的解析。
///
/// 这一页才是「信息齐全」的那一页：提货码/取件码、运单号、承运人、物流时间线全在一屏之内。
/// 新版订单中心（`order.jd.com/center/viewOrder.action?orderId=…`）只有一句
/// 「您的订单在京东【…驿站】投递完成，请上门提货」——拿错页就会得到「物流详情数据不对」。
enum JdPCDetail {
    struct Parsed {
        var pickupCode = ""
        var trackingNo = ""
        var carrier = ""
        var statusRaw = ""
        var events: [ShipEvent] = []
    }

    /// 时间线里值得当成「进展」的描述词。
    private static let eventWords = [
        "已签收", "签收", "待取件", "取件", "派送", "配送", "运输", "出库", "提交订单",
        "发货", "揽收", "到达", "投递", "自提", "提醒", "异常",
        "仓库", "拣货", "处理中", "待出库", "已下单", "下单", "打包", "送达", "备货", "已取件"
    ]

    /// 页头/表格里的字段行，不是物流节点。
    private static let noisePrefixes = [
        "收货地址", "订单号", "订单编号", "实付", "配送方式", "承运人", "运单号",
        "期望", "提货码", "打印", "确认收货", "查看发票", "申请退款", "再次购买",
        "优惠", "发票", "支付", "合计", "订单详情", "物流信息", "金额", "付款时间",
        "下单时间", "付款方式", "运费"
    ]

    /// 整页导航/页脚的文字，混进某一条物流里就删掉。
    private static let junkPhrases = [
        "京东首页", "我的订单", "我的京东", "企业采购", "客户服务", "网站导航", "手机京东",
        "网站无障碍", "购物车", "免费注册", "你好，请登录", "账户设置", "安全提醒",
        "为了您的财产安全", "谨防诈骗", "京ICP备", "法律信息", "高德地图", "返回京东首页",
        "我的关注", "我的足迹", "我的钱包", "我的优惠券", "收货地址管理"
    ]

    private static func isNoise(_ s: String) -> Bool {
        noisePrefixes.contains { s.hasPrefix($0) }
    }

    /// 详情页的状态行都很短（「已签收 取件码 15-6-2127」「待取件」「派送中」「仓库处理中」）。
    /// 「预计 11 月 30 日(周一)送达」虽然带「送达」，但它是仓库节点的备注，当描述处理。
    private static func isStatusLine(_ s: String) -> Bool {
        guard s.count <= 24 else { return false }
        if s.hasPrefix("预计") || s.hasPrefix("您的") { return false }
        return eventWords.contains { s.contains($0) }
    }

    /// 去掉夹在一条物流里的导航/页脚文字。
    private static func clean(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "□", with: " ")
        s = s.replacingOccurrences(of: "?", with: " ")
        for junk in junkPhrases {
            s = s.replacingOccurrences(of: junk, with: " ")
        }
        s = s.replacingOccurrences(of: "\t", with: " ")
        s = s.replacingOccurrences(of: "\n", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func timeOf(_ line: String, lastDate: inout String) -> String? {
        if let r = line.range(of: #"^20\d{2}-\d{2}-\d{2}"#, options: .regularExpression) {
            let date = String(line[r])
            lastDate = date
            if let t = line.range(of: #"\d{2}:\d{2}:\d{2}"#, options: .regularExpression) {
                return date + " " + String(line[t])
            }
            return date
        }
        if line.range(of: #"^\d{2}:\d{2}:\d{2}$"#, options: .regularExpression) != nil {
            return lastDate.isEmpty ? line : lastDate + " " + line
        }
        return nil
    }

    /// 时间线里会出现的状态名（按长度从长到短匹配，避免「派送」抢了「派送中」）。
    private static let statusWords = [
        "仓库处理中", "拣货完成", "打包中", "待取件", "已签收", "派送中", "运输中", "已揽收",
        "已下单", "已出库", "待发货", "待收货", "提交订单", "已完成"
    ]

    /// 一行是否「以时间戳开头」，以及它带不带日期。
    /// 京东这页的三种写法都要认：
    ///   2026-11-30/周一11:01:53   /  2026-11-29 01:10:46  /  07:58:24
    private static func timeAtLineStart(_ line: String) -> (date: String, time: String, rest: String)? {
        let pattern = #"^(\d{4}-\d{2}-\d{2})?(?:[/周][^0-9]{0,2})?(\d{2}:\d{2}:\d{2})"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let date = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
        let time = ns.substring(with: m.range(at: 2))
        let rest = ns.substring(from: m.range.location + m.range.length)
        return (date, time, rest)
    }

    private static func isPureStatus(_ line: String) -> Bool {
        guard line.count <= 6 else { return false }
        return statusWords.contains { line == $0 || line.hasPrefix($0) }
    }

    private static func leadingStatus(_ line: String) -> (status: String, rest: String)? {
        for w in statusWords where line.hasPrefix(w) {
            return (w, String(line.dropFirst(w.count)))
        }
        return nil
    }

    /// 按行扫「时间戳 → 状态 → 描述」的状态机。这是最贴这一页真实版式的解析方式：
    /// 一条物流要么写成「时间 / 状态 / 描述」，要么写成「状态 / 描述 / 时间」，
    /// 还有「08:08:24[锦州市]…正在为您派送」这种时间与描述同一行的。
    /// 只要遇到下一个时间戳就收上一条，所以页头页脚根本不会被卷进来。
    static func parseTimeline(_ fullText: String) -> [ShipEvent] {
        var text = fullText
        // 只看「货运单号」到「收货人信息」之间这段 —— 上面是订单头，下面是地址/付款/商品表
        if let a = fullText.range(of: "货运单号"), let b = fullText.range(of: "收货人信息"), a.upperBound < b.lowerBound {
            text = String(fullText[a.upperBound..<b.lowerBound])
        } else if let a = fullText.range(of: "送货方式"), let b = fullText.range(of: "收货人信息"), a.upperBound < b.lowerBound {
            text = String(fullText[a.upperBound..<b.lowerBound])
        }
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        struct Draft {
            var date: String
            var time: String
            var status: String
            var desc: [String]
        }
        var events: [ShipEvent] = []
        var lastDate = ""
        var cur: Draft?
        // 京东有几行只有描述、没有状态名（「离开盘锦转运中心」「已进入卖家仓库」），
        // 这时候沿用上一条的状态，官方 App 也是这么显示的。
        var lastStatus = ""

        func flush() {
            guard let c = cur else { return }
            var descParts = c.desc
            var status = c.status
            if status.isEmpty, let first = descParts.first, let lead = leadingStatus(first) {
                // 状态没单独成行时，从描述开头把它拆出来
                status = lead.status
                descParts[0] = lead.rest.trimmingCharacters(in: .whitespaces)
            }
            if status.isEmpty { status = lastStatus } else { lastStatus = status }
            let cleanedDesc = clean(descParts.joined(separator: " "))
            guard !(status.isEmpty && cleanedDesc.isEmpty) else { return }
            let desc = [status, cleanedDesc].filter { !$0.isEmpty }.joined(separator: " ")
            events.append(ShipEvent(id: events.count + 1, time: c.time.isEmpty ? c.date : c.time, desc: desc))
        }

        for line in lines {
            if let hit = timeAtLineStart(line) {
                flush()
                let date = hit.date.isEmpty ? lastDate : hit.date
                if !hit.date.isEmpty { lastDate = hit.date }
                var rest = hit.rest.trimmingCharacters(in: .whitespaces)
                var status = ""
                if let lead = leadingStatus(rest) {
                    status = lead.status
                    rest = lead.rest.trimmingCharacters(in: .whitespaces)
                }
                cur = Draft(date: date, time: date.isEmpty ? hit.time : date + " " + hit.time,
                            status: status, desc: rest.isEmpty ? [] : [rest])
                continue
            }
            guard var c = cur else { continue }
            if isPureStatus(line) {
                c.status = line
            } else if !isNoise(line) {
                let l = clean(line)
                if l.count >= 2 { c.desc.append(l) }
            }
            cur = c
        }
        flush()
        return events
    }

    /// - Parameters:
    ///   - text: 详情页的 `document.body.innerText`
    ///   - rowsJSON: 从 DOM 里一条条抽出来的时间线（`[{t,d}]`）；能拿到就优先用它，
    ///     因为按 innerText 切块会把页头页脚一起吞进来。
    static func parse(_ text: String, rowsJSON: String = "") -> Parsed {
        var out = Parsed()

        // 取件码：时间线里写的是「已签收 取件码 15-6-2127」；提货码栏位也认，但常常是空的
        if let code = HTMLTools.firstMatch(#"(?:取件码|提货码|自提码)\s*[:：]?\s*([0-9A-Za-z]{1,4}(?:-[0-9A-Za-z]{1,6}){1,3})"#, in: text),
           code.count >= 5 {
            out.pickupCode = code
        }
        // 京东给驿站的另一种凭据：详情页写「取件出示虚拟号码 17897653920-3781」。
        // 这种单子没有 6 位取件码，但出示这串虚拟号码照样能取，存成「取件凭据」。
        if out.pickupCode.isEmpty,
           let v = HTMLTools.firstMatch(#"取件出示虚拟号码\s*[:：]?\s*([0-9]{6,14}(?:-[0-9]{2,6})?)"#, in: text) {
            out.pickupCode = Order.pickupHintMark + v
        }
        // 京东的写法有三种：「运单号 JT…」「运单号：JT…」「运单号为 JT…」
        if let no = HTMLTools.firstMatch(#"运单号\s*(?:为|是)?\s*[:：]?\s*([A-Za-z0-9]{8,25})"#, in: text) {
            out.trackingNo = no
        }
        // 详情页「配送信息」里写的是「配送方式：京东快递」，后面还跟着一个「快递咨询」的链接，
        // innerText 会把它们粘成「京东快递快递咨询」。直接按白名单截断，别再往后吞字。
        if let carrier = HTMLTools.firstMatch(#"(?:承运人|配送方式)\s*[:：]?\s*(京东物流|京东快递|顺丰速运|顺丰快运|顺丰|申通快递|申通|圆通速递|圆通|中通快递|中通|韵达快递|韵达|极兔速递|极兔|邮政EMS|EMS|德邦快递|德邦|菜鸟直送|丹鸟)"#, in: text) {
            out.carrier = carrier
        }

        // 首选：按「时间戳—状态—描述」逐行扫（0.36.66 起）。
        // 这一页的时间戳带星期（2026-11-30/周一11:01:53），DOM 抽行的方案反而把它漏掉了。
        var events = parseTimeline(text)
        if events.count < 2 {
            let fromRows = eventsFromRows(rowsJSON)
            events = fromRows.isEmpty ? eventsFromText(text) : fromRows
        }
        // 新→旧；同一条重复出现时只留一条
        events.sort { timeKey($0.time) > timeKey($1.time) }
        var seen = Set<String>()
        events = events.filter { seen.insert($0.time + "|" + $0.desc).inserted }
        out.events = events.enumerated().map { ShipEvent(id: $0.offset + 1, time: $0.element.time, desc: $0.element.desc) }
        if let first = out.events.first {
            out.statusRaw = String(first.desc.prefix(6))
        }
        return out
    }

    /// 结构化时间线：DOM 里一条一条抽出来的 `[{t,d}]`。
    private static func eventsFromRows(_ rowsJSON: String) -> [ShipEvent] {
        guard let data = rowsJSON.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]],
              !arr.isEmpty else { return [] }
        var events: [ShipEvent] = []
        for row in arr {
            let time = (row["t"] ?? "").trimmingCharacters(in: .whitespaces)
            var raw = row["d"] ?? ""
            // 行正文里本来就带着时间戳（DOM 抽出来的是整行文字），去掉它再清洗
            if !time.isEmpty { raw = raw.replacingOccurrences(of: time, with: " ") }
            let desc = clean(raw)
            guard !time.isEmpty, desc.count >= 2 else { continue }
            // 「付款时间：」「订单编号：」这种只有标签没有内容的行，不是物流节点
            if desc.count <= 8, desc.hasSuffix("：") || desc.hasSuffix(":") { continue }
            if desc.contains("订单号") || desc.contains("实付") { continue }
            if isNoise(desc) { continue }
            // 时间线每一条都以状态词开头（运输中 / 已揽收 / 仓库处理中 / 已下单 / 提交订单 …）。
            // 「收货人信息 收货人：… 付款时间：」这种资料块里也有时间戳，但它开头不是状态词，丢掉。
            let head = String(desc.prefix(8))
            guard eventWords.contains(where: { head.contains($0) }) else { continue }
            events.append(ShipEvent(id: events.count + 1, time: time, desc: desc))
        }
        return events
    }

    /// 兜底：只按 innerText 有界配对（状态行必须紧贴在这一条时间的前 4 行内）。
    private static func eventsFromText(_ text: String) -> [ShipEvent] {
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var lastDate = ""
        var timeAt: [Int: String] = [:]
        for (i, line) in lines.enumerated() {
            var d = lastDate
            if let t = timeOf(line, lastDate: &d) {
                lastDate = d
                timeAt[i] = t
            }
        }

        var events: [ShipEvent] = []
        for (i, line) in lines.enumerated() {
            guard let time = timeAt[i] else { continue }

            // A. 自带时间的描述行：「14:14:38 正在长途运输中…」
            if line.range(of: #"^20\d{2}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}"#, options: .regularExpression) == nil,
               let r2 = line.range(of: #"^\d{2}:\d{2}:\d{2}"#, options: .regularExpression) {
                let rest = clean(String(line[r2.upperBound...]))
                if rest.count >= 4 {
                    events.append(ShipEvent(id: events.count + 1, time: time, desc: rest))
                    continue
                }
            }

            // B. 状态行 + 描述：状态必须在这一条时间上方的 4 行内，描述是两者之间的行。
            var statusIndex: Int?
            var j = i - 1
            var steps = 0
            while j >= 0 && steps < 4 {
                if timeAt[j] != nil || isNoise(lines[j]) { break }
                if isStatusLine(lines[j]) { statusIndex = j; break }
                steps += 1
                j -= 1
            }
            guard let si = statusIndex else { continue }

            var descs: [String] = [lines[si]]
            if si + 1 < i {
                for k in (si + 1)..<i {
                    let l = clean(lines[k])
                    if l.count < 2 || isNoise(l) { continue }
                    descs.append(l)
                }
            }
            let desc = clean(descs.joined(separator: " "))
            guard desc.count >= 2 else { continue }
            if desc.contains("订单号") || desc.contains("实付") { continue }
            events.append(ShipEvent(id: events.count + 1, time: time, desc: desc))
        }
        return events
    }

    /// 「2026-11-17 10:49:16」→ 可比大小的数字串；只有时间的补一个 0，排到最后去。
    private static func timeKey(_ s: String) -> String {
        let digits = s.filter { $0.isNumber }
        return digits.count >= 14 ? digits : "0" + digits
    }
}
