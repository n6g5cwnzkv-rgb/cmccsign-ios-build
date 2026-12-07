//
//  AutoEngine.swift
//  CmccSignApp iOS — 原生自动化引擎（Swift 版 v2.12）
//
//  Android 版的 CPython 引擎请求层是纯 HTTP + Cookie + 固定 Header（无签名），
//  因此 iOS 用 Swift 直接复刻核心链路，不依赖 Python 运行时。
//  覆盖：登录校验 / 每日签到 / AI豆任务领取与完成 / 保活 / 只读体检。
//

import Foundation

class AutoEngine {
    static let base = "https://wx.10086.cn"
    static let api = base + "/qwhdhub/api/mark"
    static let referer = base + "/qwhdhub/qwhdmark/1021122301"
    static let openEntry = base + "/hlwyxhdhub/act-wedrecharge/index.html?pageId=1849008675699650560"
    static let signSalt = "4xani51zw4aokw2tv73i206easvcntf2"
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148/wkwebview leadeon/12.5.6/CMCCIT"

    var onLog: ((String) -> Void)?
    private var stopped = false
    private var dry = false
    private let cookie: String
    private let userAgent: String
    private let wxLogin: Bool
    private var writes = 0
    private var okCount = 0
    private var failCount = 0
    private var skipCount = 0
    private var netCount = 0

    init(cookie: String, ua: String?, wxLogin: Bool = false) {
        self.cookie = cookie
        self.userAgent = (ua?.isEmpty == false) ? ua! : Self.ua
        self.wxLogin = wxLogin
    }

    func stop() { stopped = true }
    private func log(_ s: String) { onLog?(s) }
    private func active() -> Bool { !stopped }

    // MARK: - HTTP 层（与 Android CookieKeeper.headers 一致）

    private func headers(_ refererValue: String?) -> [String: String] {
        return [
            "User-Agent": userAgent,
            "Referer": refererValue ?? Self.referer,
            "Origin": Self.base,
            "Content-Type": "application/json;charset=UTF-8",
            "x-requested-with": "XMLHttpRequest",
            "login-check": "1",
            "Cookie": cookie,
            "Accept": "application/json, text/plain, */*"
        ]
    }

    private func raw(_ method: String, _ url: String,
                     _ body: [String: Any]?, _ refererValue: String?) -> (Int, String) {
        guard let u = URL(string: url) else { return (0, "bad url") }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = 20
        for (k, v) in headers(refererValue) { req.setValue(v, forHTTPHeaderField: k) }
        if let b = body, let d = try? JSONSerialization.data(withJSONObject: b, options: []) {
            req.httpBody = d
        }
        do {
            let (data, resp) = try URLSession.shared.synchronousDataTask(with: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (code, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (0, error.localizedDescription)
        }
    }

    @discardableResult
    private func post(_ path: String, _ body: [String: Any] = [:],
                      write: Bool = true, referer refererValue: String? = nil) -> [String: Any] {
        if write && dry {
            skipCount += 1
            log("  [dry] POST \(path)")
            return ["code": "DRY_RUN"]
        }
        let url = path.hasPrefix("http") ? path
                : Self.api + (path.hasPrefix("/") ? path : "/" + path)
        if write { writes += 1 }
        let (code, text) = raw("POST", url, body, refererValue)
        guard code == 200 else {
            netCount += 1
            log("  [fail] \(path) HTTP \(code) \(String(text.prefix(60)))")
            return ["code": "NET_ERROR", "msg": "HTTP \(code)"]
        }
        guard let obj = parseJSON(text) else {
            netCount += 1
            log("  [fail] \(path) 非 JSON \(String(text.prefix(80)))")
            return ["code": "PARSE_ERROR", "msg": String(text.prefix(80))]
        }
        return obj
    }

    private func parseJSON(_ s: String) -> [String: Any]? {
        guard let d = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private func isOK(_ o: [String: Any]) -> Bool {
        if let c = o["code"] as? String, c == "SUCCESS" { return true }
        if let s = o["success"] as? Bool, s { return true }
        return false
    }

    private func msg(_ o: [String: Any]) -> String {
        if let m = o["msg"] as? String, !m.isEmpty { return m }
        if let c = o["code"] as? String { return c }
        if let s = o["status"] as? String { return s }
        return ""
    }

    private func data(_ o: [String: Any]) -> [String: Any] {
        return o["data"] as? [String: Any] ?? [:]
    }

    private func intVal(_ v: Any?) -> Int {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) ?? 0 }
        return 0
    }

    private func todayString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        return f.string(from: Date())
    }

    // MARK: - 登录 / 概览

    func validate() -> Bool {
        let r = post("/user/info", ["appVersion": "12.5.6", "miniVersion": ""], write: false)
        if isOK(r) {
            let name = data(r)["nickName"] as? String ?? ""
            log("  登录有效" + (name.isEmpty ? "" : " · \(name)"))
            return true
        }
        if !wxLogin {
            log("  登录态失效：当前 Cookie 不是 wx.10086.cn 登录态")
            log("  处理：抓包时打开「中国移动APP签到页」，导含 /qwhdhub/api/mark/ 请求的 HAR")
        } else {
            log("  登录态失效：\(msg(r))")
            log("  处理：Cookie 可能过期，重新抓包导入")
        }
        return false
    }

    func relogin() {
        log("== 刷新登录态 ==")
        if validate() { log("  当前 Cookie 有效，无需重登"); return }
        log("  请使用「我的 → 一键登录/续期」走 SSO 动态换票（免抓包）")
        log("  若提示未装载长期凭证：导入一次含 SSO 登录请求的 HAR 即可")
    }

    func overview() {
        log("== 只读体检 · Swift 原生引擎 ==")
        guard !cookie.isEmpty else { log("  未找到登录 Cookie：请到「我的」导入含签到页请求的 HAR"); return }
        guard validate() else { return }
        let st = post("/mark31/markstatus", [:], write: false)
        let cal = data(st)["markstatus"] as? [[String: Any]] ?? []
        let signed = cal.filter { ["1", "2"].contains(String(describing: $0["status"] ?? "")) }.count
        log("  本月已签到 \(signed) 天")
        let t = post("/task/taskList", ["client": "app", "clientVersion": "12.5.6",
                                        "marketName": "", "pageNo": 1, "pageSize": 100], write: false)
        if isOK(t) {
            let td = data(t)
            let list = td["tasks"] as? [[String: Any]] ?? td["taskLists"] as? [[String: Any]] ?? []
            log("  活动任务 \(list.count) 个 · 当前 AI豆 \(String(describing: td["currentFee"] ?? "--"))")
        } else {
            log("  任务列表读取失败：\(msg(t))")
        }
        log("== 体检完成 ==")
    }

    func keepalive() {
        log("== 票据保活 ==")
        guard !cookie.isEmpty else { log("  未找到登录 Cookie：请到「我的」导入含签到页请求的 HAR"); return }
        if !validate() { log("  保活失败：登录态失效，请重新导入 HAR"); return }
        let r = post("/mark31/markstatus", [:], write: false)
        if isOK(r) || r["code"] == nil { log("  保活完成，票据已续期") }
        else { log("  保活响应：\(msg(r))") }
    }

    func seedRefresh() {
        // v2.17：AI豆苗养成记完整闭环（SSO ticket → phone token → 成长任务/签到/领奖）
        let seed = SeedService()
        seed.onLog = { [weak self] line in self?.onLog?(line) }
        seed.refresh()
    }

    // MARK: - 每日签到

    func sign() {
        log("== 阶段1 每日签到 ==")
        let st = post("/mark31/markstatus", [:], write: false)
        let cal = data(st)["markstatus"] as? [[String: Any]] ?? []
        let today = todayString()
        var current = ""
        for x in cal where String(describing: x["date"] ?? "") == today {
            current = String(describing: x["status"] ?? "")
        }
        if current == "1" || current == "2" {
            skipCount += 1
            log("  今日已签到（状态 \(current)）")
            claimChance(nil)
            return
        }
        let r = post("/mark31/domark", ["date": today])
        if isOK(r) {
            okCount += 1
            log("  签到成功")
            claimChance(data(r)["taskAwardChance"] as? [[String: Any]])
        } else if msg(r).contains("已签到") || String(describing: r["status"] ?? "") == "HAVE_MARKED" {
            skipCount += 1
            log("  今日已签到（服务端确认）")
        } else {
            failCount += 1
            log("  签到失败：\(msg(r))")
        }
    }

    private func claimChance(_ chances: [[String: Any]]?) {
        var list = chances
        if list == nil {
            let r = post("/mark31/taskAwardChance", [:], write: false)
            list = r["data"] as? [[String: Any]]
        }
        for item in list ?? [] {
            guard !active() else { return }
            let pid = String(describing: item["id"] ?? "")
            if pid.isEmpty || pid == "0" { continue }
            let r = post("/mark31/taskAward/\(pid)", [:])
            if isOK(r) {
                okCount += 1
                log("  签到奖励领取成功 id=\(pid)")
            } else {
                log("  签到奖励领取失败 id=\(pid) \(msg(r))")
            }
        }
    }

    // MARK: - AI豆活动任务

    private func taskState(_ t: [String: Any]) -> String {
        let award = intVal(t["awardType"])
        let status = intVal(t["status"])
        let second = intVal(t["secondStatus"])
        if (award == 1 && status == 2) || (award == 2 && status == 2 && second == 1) || (award == 3 && status == 2) {
            return "COMPLETED"
        }
        if (award == 1 && status == 0) || (award == 2 && status == 0 && second == 0) || (award == 3 && status == 0) {
            return "NOT_START"
        }
        if award == 2 && second == 0 && status == 2 { return "SECOND_GIFT" }
        return "MIDDLE"
    }

    private func taskSign(_ tid: String) -> (String, String) {
        let rnd = Self.signSalt + String(Int(Date().timeIntervalSince1970 * 1000))
        return (md5Hex("\(tid)|\(rnd)"), rnd)
    }

    private func claimTask(_ t: [String: Any]) -> Bool {
        let tid = String(describing: t["taskId"] ?? "")
        let name = String(describing: t["taskName"] ?? "")
        if name.contains("邀好友") || name.contains("分享") {
            skipCount += 1
            return false
        }
        let path = taskState(t) == "SECOND_GIFT" ? "/task/getTaskSecondAward" : "/task/getTaskAward"
        let r = post(path, ["taskId": tid])
        if isOK(r) {
            okCount += 1
            log("    领取成功 \(tid) \(name)")
            return true
        }
        let m = msg(r)
        if m.contains("已领") || m.contains("已发放") {
            skipCount += 1
            return false
        }
        failCount += 1
        log("    领取失败 \(tid) \(m)")
        return false
    }

    private func openFinish(_ t: [String: Any]) -> Bool {
        let jump = t["jumpUrl"] as? String ?? ""
        guard let r = jump.range(of: "taskToken=") else { return false }
        let token = String(jump[r.upperBound...]).components(separatedBy: "&").first ?? ""
        guard !token.isEmpty else { return false }
        let info = post("/hlwyxhdhub/api/open/_pub/task/getOneTaskInfo",
                        ["jtToken": token], write: false, referer: Self.openEntry)
        guard isOK(info), let ct = data(info)["cToken"] as? String, !ct.isEmpty else { return false }
        let fin = post("/hlwyxhdhub/api/open/_pub/task/openFinish",
                       ["cToken": ct], referer: Self.openEntry)
        return isOK(fin)
    }

    private func completeTask(_ t: [String: Any]) -> Bool {
        let tid = String(describing: t["taskId"] ?? "")
        guard !tid.isEmpty else { return false }
        let jump = t["jumpUrl"] as? String ?? ""
        let (sign, rnd) = taskSign(tid)
        let payload: [String: Any] = [
            "taskId": tid,
            "taskType": t["taskCategory"] ?? t["taskType"] ?? "",
            "sign": sign,
            "random": rnd
        ]
        var r = post("/task/finishTask", payload)
        if !isOK(r) && msg(r).contains("未达到") && !jump.isEmpty {
            r = post("/task/finishTask", payload, referer: jump)
        }
        if isOK(r) {
            okCount += 1
            return true
        }
        let m = msg(r)
        if (m.contains("特殊处理") || m.contains("openFinish")) && openFinish(t) {
            okCount += 1
            return true
        }
        if ["特殊处理", "公众号", "关注", "真机", "APP内"].contains(where: { m.contains($0) }) {
            skipCount += 1
            return false
        }
        failCount += 1
        log("    完成任务 \(tid) 失败：\(m)")
        return false
    }

    func tasks(attempt: Bool, max: Int = 20) {
        log("== 阶段2 活动任务 ==")
        let r = post("/task/taskList", ["client": "app", "clientVersion": "12.5.6",
                                        "marketName": "", "pageNo": 1, "pageSize": 100], write: false)
        guard isOK(r) else {
            failCount += 1
            log("  任务列表失败：\(msg(r))")
            return
        }
        let td = data(r)
        let list = td["tasks"] as? [[String: Any]] ?? td["taskLists"] as? [[String: Any]] ?? []
        let claimable = list.filter { ["MIDDLE", "SECOND_GIFT"].contains(taskState($0)) }
        let pending = list.filter { taskState($0) == "NOT_START" }
        log("  任务 \(list.count) 个 · AI豆 \(String(describing: td["currentFee"] ?? "--"))；可领 \(claimable.count)，未完成 \(pending.count)")
        for t in claimable {
            guard active() else { return }
            _ = claimTask(t)
        }
        guard attempt else {
            log("  自动完成任务未开启（只读）")
            return
        }
        let candidates = pending.filter {
            ["2", "3", "8", "10"].contains(String(describing: $0["taskCategory"] ?? ""))
                && String(describing: $0["jumpUrlType"] ?? "1") == "1"
        }
        let picked = Array(candidates.prefix(max))
        guard !picked.isEmpty else {
            log("  没有可自动完成的 App 内任务")
            return
        }
        log("  尝试自动完成 \(picked.count) 个 App 内任务")
        var completed: [String] = []
        for t in picked {
            guard active() else { return }
            let tid = String(describing: t["taskId"] ?? "")
            if completeTask(t) {
                completed.append(tid)
                log("    已完成 \(tid) \(String(describing: t["taskName"] ?? ""))")
            } else {
                log("    未能自动完成 \(tid)")
            }
        }
        guard !completed.isEmpty else { return }
        let r2 = post("/task/taskList", ["client": "app", "clientVersion": "12.5.6",
                                         "marketName": "", "pageNo": 1, "pageSize": 100], write: false)
        guard isOK(r2) else { return }
        let td2 = data(r2)
        let fresh = td2["tasks"] as? [[String: Any]] ?? td2["taskLists"] as? [[String: Any]] ?? []
        for t in fresh {
            guard active() else { return }
            let tid = String(describing: t["taskId"] ?? "")
            if completed.contains(tid) && ["MIDDLE", "SECOND_GIFT"].contains(taskState(t)) {
                _ = claimTask(t)
            }
        }
    }

    // MARK: - 总入口

    func run(ids: [String], dryRun: Bool) {
        stopped = false
        dry = dryRun
        log("== \(dryRun ? "只读检查" : "真实执行") · Swift 原生引擎 ==")
        log("  已选任务：\(ids.joined(separator: ", "))")
        guard !cookie.isEmpty else {
            log("  未找到登录 Cookie：请到「我的」导入 HAR / cookie.txt")
            log("  需含 wx.10086.cn 签到页请求（/qwhdhub/api/mark/*）")
            return
        }
        guard validate() else { return }
        for id in ids {
            guard active() else { log("  [停止] 已中止"); break }
            switch id {
            case "probe": overview()
            case "sign": sign()
            case "tasks": tasks(attempt: !dryRun)
            case "keepalive": keepalive()
            case "seed": seedRefresh()
            case "gold": log("  [AI豆兑换] 需在「价格开关」显式开启，iOS 版不执行兑换写操作")
            case "wed": log("  [周三充值日] 涉及真实充值，iOS 版跳过")
            default: log("  未知任务 \(id)")
            }
        }
        log("== 结束 · 写请求 \(writes) | 成功 \(okCount) | 跳过 \(skipCount) | 失败 \(failCount) | 网络 \(netCount) ==")
    }
}
