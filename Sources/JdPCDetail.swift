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
        // 京东的写法有三种：「运单号 JT…」「运单号：JT…」「运单号为 JT…」
        if let no = HTMLTools.firstMatch(#"运单号\s*(?:为|是)?\s*[:：]?\s*([A-Za-z0-9]{8,25})"#, in: text) {
            out.trackingNo = no
        }
        // 详情页「配送信息」里写的是「配送方式：京东快递」，后面还跟着一个「快递咨询」的链接，
        // innerText 会把它们粘成「京东快递快递咨询」。直接按白名单截断，别再往后吞字。
        if let carrier = HTMLTools.firstMatch(#"(?:承运人|配送方式)\s*[:：]?\s*(京东物流|京东快递|顺丰速运|顺丰快运|顺丰|申通快递|申通|圆通速递|圆通|中通快递|中通|韵达快递|韵达|极兔速递|极兔|邮政EMS|EMS|德邦快递|德邦|菜鸟直送|丹鸟)"#, in: text) {
            out.carrier = carrier
        }

        var events = eventsFromRows(rowsJSON)
        if events.isEmpty {
            events = eventsFromText(text)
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
