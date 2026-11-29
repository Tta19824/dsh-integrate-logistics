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

    /// 时间线里值得当成「进展」的描述词。页头也有日期（期望自提日期之类），
    /// 不加这层过滤会把收货地址当成一条物流。
    private static let eventWords = [
        "已签收", "签收", "待取件", "取件", "派送", "配送", "运输", "出库", "提交订单",
        "发货", "揽收", "到达", "投递", "自提", "提醒", "异常",
        "仓库", "拣货", "处理中", "待出库", "已下单", "下单", "打包", "送达", "备货", "已取件"
    ]

    /// 页头/表格里的字段行，不是物流节点。
    private static let noisePrefixes = [
        "收货地址", "订单号", "订单编号", "实付", "配送方式", "承运人", "运单号",
        "期望", "提货码", "打印", "确认收货", "查看发票", "申请退款", "再次购买",
        "优惠", "发票", "支付", "合计", "订单详情", "物流信息", "金额"
    ]

    private static func isNoise(_ s: String) -> Bool {
        noisePrefixes.contains { s.hasPrefix($0) }
    }

    /// 详情页的状态行都很短（「已签收 取件码 15-6-2127」「待取件」「派送中」「仓库处理中」）。
    /// 描述行长得多，单独成段的描述不带状态词，靠长度区分。
    /// 「预计 11 月 30 日(周一)送达」虽然带「送达」，但它是仓库节点的备注，当描述处理。
    private static func isStatusLine(_ s: String) -> Bool {
        guard s.count <= 24 else { return false }
        if s.hasPrefix("预计") || s.hasPrefix("您的") { return false }
        return eventWords.contains { s.contains($0) }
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

    static func parse(_ text: String) -> Parsed {
        var out = Parsed()
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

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

        // 第一遍：认出所有带时间的行，得到每行的完整时间。
        var lastDate = ""
        var timeAt: [Int: String] = [:]
        for (i, line) in lines.enumerated() {
            var d = lastDate
            if let t = timeOf(line, lastDate: &d) {
                lastDate = d
                timeAt[i] = t
            }
        }

        // 第二遍：按「块」切。京东详情页是「状态 → 描述 → 时间」竖排，
        // 所以每行时间之前、上一个时间之后的那几行，才属于这条物流。
        // （旧写法是「时间上下各找一行状态」，会把下一条的状态抢过来、把描述整段丢掉，
        //   「仓库处理中 / 预计 11 月 30 日送达」这种节点就是这么消失的。）
        var events: [ShipEvent] = []
        var id = 0
        var cursor = 0
        let timeIndices = timeAt.keys.sorted()
        for ti in timeIndices {
            guard let time = timeAt[ti] else { continue }
            var block = lines[cursor..<ti].filter { !isNoise($0) }
            cursor = ti + 1

            // 有的页面把描述写在时间之后（「派送中」→ 时间 → 描述），块为空时补一次
            if block.isEmpty, ti + 1 < lines.count, timeAt[ti + 1] == nil,
               !isNoise(lines[ti + 1]) {
                block = [lines[ti + 1]]
            }
            guard !block.isEmpty else { continue }

            var status = ""
            var descs: [String] = []
            for line in block {
                if status.isEmpty && isStatusLine(line) {
                    status = line
                } else {
                    descs.append(line)
                }
            }
            let body = descs.joined(separator: " ")
            let desc: String
            if status.isEmpty {
                desc = body
            } else if body.isEmpty {
                desc = status
            } else {
                desc = status + " " + body
            }
            guard desc.count >= 2 else { continue }

            // 列表页文本里「订单号：」+ 下单时间那种残句，以前被拼成了假轨迹，这里一律丢掉
            if desc.contains("订单号") || desc.contains("实付") { continue }

            id += 1
            events.append(ShipEvent(id: id, time: time, desc: desc))
        }

        // 新→旧；同一条重复出现时只留一条
        events.sort { timeKey($0.time) > timeKey($1.time) }
        var seen = Set<String>()
        events = events.filter { seen.insert($0.time + "|" + $0.desc).inserted }
        // id 重新编号，保证第一眼看到的是最新一条
        out.events = events.enumerated().map { ShipEvent(id: $0.offset + 1, time: $0.element.time, desc: $0.element.desc) }
        if let first = out.events.first {
            out.statusRaw = String(first.desc.prefix(6))
        }
        return out
    }

    /// 「2026-11-17 10:49:16」→ 可比大小的数字串；只有时间的补一个 0，排到最后去。
    private static func timeKey(_ s: String) -> String {
        let digits = s.filter { $0.isNumber }
        return digits.count >= 14 ? digits : "0" + digits
    }
}
