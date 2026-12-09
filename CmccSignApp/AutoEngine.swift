//
//  AutoEngine.swift
//  CmccSignApp iOS — 原生自动化引擎（Swift 版 v2.12）
//
//  Android 版的 CPython 引擎请求层是纯 HTTP + Cookie + 固定 Header（无签名），
//  因此 iOS 用 Swift 直接复刻核心链路，不依赖 Python 运行时。
//  覆盖：登录校验 / 每日签到 / AI豆任务领取与完成 / 保活 / 只读体检。
//

import Foundation
import CommonCrypto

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
    private var activityOffline = false
    private var lingxiToken = ""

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

    /// v2.25：读取随包会话里的灵犀令牌；HAR 未捕获时为空，激活阶段按跳过处理。
    private static func bundledLingxiToken() -> String {
        guard let u = Bundle.main.url(forResource: "wxsession", withExtension: "json", subdirectory: "assets"),
              let raw = try? Data(contentsOf: u),
              let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return "" }
        return j["lingxiToken"] as? String ?? ""
    }

    /// v2.25：官方公告「本月秒杀、组团活动暂时下线」时，相关入口按跳过而非失败计。
    private func detectActivityStatus() {
        let info = post("/info/commonInfo", [:], write: false)
        let d = data(info)
        if let cfg = d["seckillCfg"] as? String, cfg == "0" { activityOffline = true }
        let notice = (d["signNoticeList"] as? [String: Any])?["noticeText"] as? String ?? ""
        if notice.contains("秒杀") && (notice.contains("下线") || notice.contains("暂停")) { activityOffline = true }
        if activityOffline { log("  [活动公告] 秒杀/组团本月下线，相关任务自动跳过") }
    }

    /// v2.25：第8签起部分奖品需在灵犀超级加倍活动激活；无令牌不伪造请求。
    private func activateLingxiIfNeeded() {
        guard !lingxiToken.isEmpty else {
            skipCount += 1
            log("  [灵犀超级加倍] 未捕获 lingxi_sign_token，跳过激活（不计失败）")
            return
        }
        let r = post("https://wx.10086.cn/qwhdhub/api/diyLxWelfareOfficer/diyFinishClockIn?enableSessionTokenTrust=true",
                     ["lxParam": lingxiToken, "channelName": "app"], referer: Self.referer)
        if isOK(r) {
            okCount += 1
            log("  [灵犀超级加倍] 激活成功")
        } else {
            failCount += 1
            log("  [灵犀超级加倍] 激活失败：\(msg(r))")
        }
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
            activateLingxiIfNeeded()
            return
        }
        let r = post("/mark31/domark", ["date": today])
        if isOK(r) {
            okCount += 1
            log("  签到成功")
            claimChance(data(r)["taskAwardChance"] as? [[String: Any]])
            activateLingxiIfNeeded()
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
            guard active() else { return }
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
        let nonActionable = ["特殊处理", "公众号", "关注", "真机", "APP内", "需打开", "请打开",
                             "需前往", "请前往", "需安装", "请安装", "第三方", "活动已结束",
                             "活动未开始", "暂未开放", "已下线", "无资格", "不符合条件"]
        if nonActionable.contains(where: { m.contains($0) }) {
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

    // MARK: - v2.24 拓展活动（移植 wsng911/CMCC-sign / yuriyoung997 v1.6.2 修复）
    // 三项真修复：wallet_key remain→winRemain（旧版次数恒为0）、game666 补抽奖、追剧抽奖周日窗口。

    private struct ExtraAct {
        let name: String
        let component: String
        let walletKey: String
        let cost: Int
        let countKey: String?       // 周六游戏币用 remain 上限；winRemain 类为 nil
        let weekday: Int?           // ISO 周几，追剧=7；nil 不限制
        let stopOnMiss: Bool
        let entry: String           // 必须最后：与 initialize 调用参数顺序一致
    }
    private static let extraActs: [ExtraAct] = [
        ExtraAct(name: "周六游戏中心", component: "50HQAg0-9YaSW4St7MDT",
                 walletKey: "remainGameVal", cost: 10, countKey: "remain",
                 weekday: nil, stopOnMiss: true,
                 entry: "https://wx.10086.cn/qwhdhub/diy-client/1126086939?A_C_CODE=pXMkQhEmZ7&channelId=P00000119581"),
        ExtraAct(name: "追剧领福利", component: "4EC96l0-9btuobajC9Yu",
                 walletKey: "winRemain", cost: 1, countKey: nil,
                 weekday: 7, stopOnMiss: false,
                 entry: "https://wx.10086.cn/qwhdhub/diy-client/1126082530?A_C_CODE=10hep1ZhkL&channelId=P00000119581"),
        ExtraAct(name: "全民掼蛋挑战赛", component: "7M6vIq0-TFMj5T-ZGjks",
                 walletKey: "winRemain", cost: 1, countKey: nil,
                 weekday: nil, stopOnMiss: false,
                 entry: "https://wx.10086.cn/qwhdhub/diy-client/1126090514?A_C_CODE=aEvxYYAV3C&channelId=P00000119581")
    ]
    private static let cmliveBase = "https://v.cmcc-cs.cn/cmlive/api"
    private static let cmliveSourceID = "017027"
    private static let videoRef = "https://v.cmcc-cs.cn/cmlive/live/feed?id=102518&cmliveChannelId=203&belongChannelId=203&secondChannel=spr&openSelfResearch=1&tagId=157&jtCode=1"

    private func isoWeekday() -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let w = cal.component(.weekday, from: Date())   // 1=周日 ... 7=周六
        return (w + 5) % 7 + 1                          // 转 ISO：1=周一 ... 7=周日
    }

    /// GET 请求（拓展活动任务清单/抽奖次数/签到状态均为 GET）
    @discardableResult
    private func get(_ path: String, referer: String? = nil,
                     extraHeaders: [String: String] = [:]) -> [String: Any] {
        let url = path.hasPrefix("http") ? path : Self.base + (path.hasPrefix("/") ? path : "/" + path)
        guard let u = URL(string: url) else { return ["code": "BAD_URL"] }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        var h = headers(referer)
        for (k, v) in extraHeaders { h[k] = v }
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (d, resp) = try URLSession.shared.synchronousDataTask(with: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                netCount += 1
                return ["code": "NET_ERROR", "msg": "HTTP \(code)"]
            }
            return parseJSON(String(data: d, encoding: .utf8) ?? "") ?? ["code": "PARSE_ERROR"]
        } catch {
            netCount += 1
            return ["code": "NET_ERROR", "msg": error.localizedDescription]
        }
    }

    /// 活动扩展 POST（可覆盖 Referer / 额外头）
    @discardableResult
    private func postEx(_ path: String, _ body: [String: Any] = [:],
                        referer: String?, extraHeaders: [String: String] = [:]) -> [String: Any] {
        if dry { skipCount += 1; log("  [dry] POST \(path)"); return ["code": "DRY_RUN"] }
        let url = path.hasPrefix("http") ? path : Self.base + (path.hasPrefix("/") ? path : "/" + path)
        guard let u = URL(string: url) else { return ["code": "BAD_URL"] }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        var h = headers(referer)
        for (k, v) in extraHeaders { h[k] = v }
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        if let b = try? JSONSerialization.data(withJSONObject: body, options: []) { req.httpBody = b }
        writes += 1
        do {
            let (d, resp) = try URLSession.shared.synchronousDataTask(with: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                netCount += 1
                return ["code": "NET_ERROR", "msg": "HTTP \(code)"]
            }
            return parseJSON(String(data: d, encoding: .utf8) ?? "") ?? ["code": "PARSE_ERROR"]
        } catch {
            netCount += 1
            return ["code": "NET_ERROR", "msg": error.localizedDescription]
        }
    }

    // MARK: - v2.20 游戏打卡 / 限时券（2026-12-07 13:53 HAR 实证）

    private static let gameRef = "https://wx.10086.cn/qwhdhub/diy-client/1126086939?A_C_CODE=pXMkQhEmZ7&channelId=P00000003906"

    func gameClockIn() {
        log("== 移动游戏中心 · 每日打卡 + 游戏币抽奖 ==")
        // v2.24：打卡后顺手花掉游戏币（公开版修复：旧版只攒不抽）
        let st = post("https://wx.10086.cn/qwhdhub/api/diySaturdayGame/getClockInStatus",
                      [:], write: false, referer: Self.gameRef)
        guard isOK(st) else {
            failCount += 1
            log("  打卡状态查询失败：\(msg(st))")
            return
        }
        let d = data(st)
        let message = d["message"] as? String ?? ""
        let days = intVal(d["consecutiveDays"])
        log("  连续 \(days) 天 · \(message.isEmpty ? "状态已读取" : message)")
        if message.contains("已签到") {
            skipCount += 1
            return
        }
        let r = post("https://wx.10086.cn/qwhdhub/api/diySaturdayGame/clockIn",
                     [:], referer: Self.gameRef)
        if isOK(r) {
            okCount += 1
            log("  游戏打卡成功（游戏币已入账）")
        } else if msg(r).contains("已签到") {
            skipCount += 1
            log("  今日已签到（服务端确认）")
        } else {
            failCount += 1
            log("  游戏打卡失败：\(msg(r))")
        }
        extraLottery(Self.extraActs[0], referer: Self.gameRef)
    }

    /// 通用 diyLottery 抽奖（wallet_key 已修复为 winRemain/remainGameVal）
    private func extraLottery(_ act: ExtraAct, referer: String) {
        let remPath = "/qwhdhub/diyLottery/period/remain/\(act.component)"
        let rem = get(remPath, referer: referer)
        guard isOK(rem) else {
            log("  [\(act.name)] 抽奖次数查询失败：\(msg(rem))")
            return
        }
        let d = data(rem)
        let wallet = intVal(d[act.walletKey])
        var n = wallet / max(act.cost, 1)
        if let ck = act.countKey { n = min(n, intVal(d[ck])) }
        log("  [\(act.name)] 抽奖余额 \(wallet)（\(act.cost)/次）→ 可抽 \(n) 次")
        if let wd = act.weekday, isoWeekday() != wd {
            log("    未到窗口（周 \(wd) 开放），本次不消耗")
            return
        }
        guard n > 0 else { return }
        if dry { log("  [dry] 本应抽奖 \(n) 次"); return }
        for _ in 0..<n {
            guard active() else { break }
            let r = get("/qwhdhub/diyLottery/lotterySafely/\(act.component)", referer: referer)
            if isOK(r), let arr = r["data"] as? [[String: Any]],
               let prize = arr.first?["prizeName"] as? String, !prize.isEmpty {
                okCount += 1
                log("    ✓ \(prize)")
            } else if r["code"] as? String == "NOT_WON" || isOK(r) {
                skipCount += 1
                log("    未中奖" + (act.stopOnMiss ? "（停）" : ""))
                if act.stopOnMiss { break }
            } else {
                failCount += 1
                log("    抽奖失败：\(msg(r))")
                break
            }
            Thread.sleep(forTimeInterval: Double.random(in: 1.2...2.8))
        }
    }

    /// diyTask 代币任务：做完立刻回查 taskStage 确认，未确认不算成功
    private func extraTasks(_ act: ExtraAct, referer: String) {
        let path = "/qwhdhub/diyTask/list/\(act.component)"
        let list = get(path, referer: referer)
        guard let tasks = list["data"] as? [[String: Any]] else {
            log("  [\(act.name)] 代币任务清单获取失败：\(msg(list))")
            return
        }
        let todo = tasks.filter { String(describing: $0["taskStage"] ?? "") == "UNDO" }
        if todo.isEmpty || dry {
            log("  [\(act.name)] 代币任务 \(tasks.count) 个，待办 \(todo.count) 个")
            return
        }
        var done = 0
        for t in todo {
            guard active() else { break }
            let tid = String(describing: t["taskId"] ?? "")
            guard !tid.isEmpty else { continue }
            _ = postEx("/qwhdhub/diyTask/finish/\(tid)", [:], referer: referer)
            let chk = get(path, referer: referer)
            let cur = (chk["data"] as? [[String: Any]] ?? []).first {
                String(describing: $0["taskId"] ?? "") == tid
            }
            if cur == nil || String(describing: cur?["taskStage"] ?? "") == "DONE" {
                done += 1
                okCount += 1
            }
            Thread.sleep(forTimeInterval: Double.random(in: 1.0...2.5))
        }
        log("  [\(act.name)] 代币任务待办 \(todo.count) 个，完成 \(done) 个")
    }

    /// 追剧领福利：签到 + cmlive 视频站每日视频任务
    private func videoDay(referer: String) {
        let query = "/qwhdhub/api/diyVideoDayRedesign/sign/querySignStatus"
        let st = get(query, referer: referer)
        let signed = String(describing: data(st)["todaySignFlag"] ?? "") == "1"
        if signed {
            skipCount += 1
            log("  [追剧领福利] 今日已签到")
        } else if dry {
            log("  [dry] [追剧领福利] 本应签到一次")
        } else {
            let r = get("/qwhdhub/api/diyVideoDayRedesign/sign/doSign", referer: referer)
            if isOK(r) { okCount += 1; log("  [追剧领福利] 签到成功") }
            else { failCount += 1; log("  [追剧领福利] 签到失败：\(msg(r))") }
        }
        // 视频任务清单
        let tl = get("/qwhdhub/api/diyVideoDayRedesign/task/queryDiyVideoTask", referer: referer)
        guard isOK(tl) else { log("  [追剧领福利] 视频任务清单失败：\(msg(tl))"); return }
        let todo = (data(tl)["undoTodayTaskList"] as? [[String: Any]] ?? []).filter {
            String(describing: $0["taskStage"] ?? "") == "UNDO" && intVal($0["todayRemain"]) > 0
        }
        if todo.isEmpty { log("  [追剧领福利] 视频任务今日已完成"); return }
        if dry { log("  [dry] [追剧领福利] 视频任务待办 \(todo.count) 个"); return }
        guard let jwt = cmliveLogin(referer: referer) else {
            log("  [追剧领福利] 视频站登录失败，跳过视频任务")
            return
        }
        var ok = 0
        for _ in 0..<min(todo.count, 5) {
            guard active() else { break }
            let cur = get("/qwhdhub/api/diyVideoDayRedesign/task/queryDiyVideoTask", referer: referer)
            let nowTodo = (data(cur)["undoTodayTaskList"] as? [[String: Any]] ?? []).filter {
                String(describing: $0["taskStage"] ?? "") == "UNDO" && intVal($0["todayRemain"]) > 0
            }
            guard let task = nowTodo.first else { break }
            let name = task["name"] as? String ?? "看精彩视频"
            var jt = String(describing: task["param"] ?? "")
            if !jt.hasPrefix("QWHD_"), let tid = task["taskId"] { jt = "QWHD_\(tid)" }
            guard !jt.isEmpty else { log("    \(name) 缺少 jtToken"); break }
            let ref = Self.videoRef + "&jtToken=" + jt
            let auth = ["authorization": jwt, "origin": "https://v.cmcc-cs.cn",
                        "x-requested-with": "XMLHttpRequest"]
            // token 走 querystring
            let qinfo = get("\(Self.cmliveBase)/advert/lottery/getFiveMinuteTaskInfo?token=\(jt)",
                            referer: ref, extraHeaders: auth)
            let obj = qinfo["object"] as? [String: Any] ?? [:]
            guard String(describing: qinfo["rtnCode"] ?? "") == "0",
                  String(describing: obj["code"] ?? "") == "SUCCESS",
                  let dd = obj["data"] as? [String: Any] else {
                log("    \(name) 取任务失败：\(qinfo["rtnCode"] ?? "") \(msg(obj))")
                break
            }
            let status = String(describing: dd["status"] ?? "")
            if status == "0" { ok += 1; Thread.sleep(forTimeInterval: 1); continue }
            guard status == "1", let ct = dd["cToken"] as? String, !ct.isEmpty else {
                log("    \(name) 状态异常：\(status)")
                break
            }
            let fin = get("\(Self.cmliveBase)/advert/lottery/fiveMinuteTaskFinish?token=\(ct)",
                          referer: ref, extraHeaders: auth)
            let fobj = fin["object"] as? [String: Any] ?? [:]
            if String(describing: fin["rtnCode"] ?? "") == "0", fobj["data"] != nil {
                ok += 1; log("    \(name) 完成 ✓")
            } else {
                log("    \(name) 上报失败：\(fin["rtnCode"] ?? "") \(msg(fobj))")
                break
            }
            Thread.sleep(forTimeInterval: 1)
        }
        log("  [追剧领福利] 视频任务完成 \(ok) 次")
    }

    /// cmlive 视频站换票：YDRZ token → cmpassLoginByCmToken → jwt
    private func cmliveLogin(referer: String) -> String? {
        let y = get("/qwhdhub/user/getYDRZToken?targetSourceId=\(Self.cmliveSourceID)", referer: referer)
        guard isOK(y), let ydrz = data(y)["data"] as? String, !ydrz.isEmpty else { return nil }
        let auth = ["origin": "https://v.cmcc-cs.cn", "x-requested-with": "XMLHttpRequest",
                    "accept-language": "zh-CN,zh-Hans;q=0.9"]
        let r = postEx("\(Self.cmliveBase)/user/auth/cmpassLoginByCmToken",
                       ["cmpassToken": ydrz], referer: Self.videoRef, extraHeaders: auth)
        guard String(describing: r["rtnCode"] ?? "") == "0",
              let jwt = r["object"] as? String, !jwt.isEmpty else { return nil }
        return jwt
    }

    /// 三个拓展活动的统一入口（追剧/掼蛋本地此前完全没有）
    func extraActivities() {
        log("== 拓展活动 · 追剧领福利 / 全民掼蛋 ==")
        guard active() else { return }
        let video = Self.extraActs[1]
        videoDay(referer: video.entry)
        extraTasks(video, referer: video.entry)
        extraLottery(video, referer: video.entry)
        guard active() else { return }
        let g666 = Self.extraActs[2]
        extraTasks(g666, referer: g666.entry)
        extraLottery(g666, referer: g666.entry)
    }

    /// v2.21：周三充值日 —— 只做「浏览签到活动页面」(llym) 纯签到，
    /// 绝不碰 czhf(单笔充值1元)、ljdk*(邀请打卡)、yqyh(邀请助力) 等真充值/助力任务。
    func wedCheckIn() {
        log("== 周三充值日 · 仅签到（不充值/不邀请） ==")
        let ref = "https://wx.10086.cn/hlwyxhdhub/act-wedrecharge/index.html?pageId=1849008675699650560&channelId=P00000003915"
        let st = post("https://wx.10086.cn/hlwyxhdhub/api/wedrecharge/querySignActInfo",
                      [:], write: false, referer: ref)
        let d = data(st)
        let signed = String(describing: d["isTodaySign"] ?? "") == "1"
        if signed {
            skipCount += 1
            log("  今日已签到，跳过")
            return
        }
        guard !dry else { log("  [dry] 本应签到一次（llym 浏览签到页）"); return }
        // HAR 实证：signFinishTask {"taskId":"llym"} → code 0 success，纯签到零充值
        let r = post("https://wx.10086.cn/hlwyxhdhub/api/wedrecharge/signFinishTask",
                     ["taskId": "llym"], referer: ref)
        let code = String(describing: r["code"] ?? "")
        if code == "0" {
            okCount += 1
            log("  签到成功（llym，未产生充值）")
        } else if code == "160030" {
            failCount += 1
            log("  签到接口限流/网络异常（160030），可稍后重试")
        } else {
            failCount += 1
            log("  签到失败：\(code) \(msg(r))")
        }
    }

    func seckillCoupons() {
        log("== 限时秒杀券 · 只读查询 ==")
        let r = post("https://wx.10086.cn/qwhdhub/diyLottery/querySeckillCoupons",
                     ["componentId": "50E3cC0-lD5Gw0gMrrZ9"],
                     write: false, referer: Self.gameRef)
        guard isOK(r) else {
            failCount += 1
            log("  限时券查询失败：\(msg(r))")
            return
        }
        let rows = r["data"] as? [[String: Any]] ?? []
        log("  限时券 \(rows.count) 组")
        for row in rows.prefix(5) {
            guard let session = row["activitySession"] as? [String: Any] else { continue }
            let start = String(describing: session["startTime"] ?? "")
            let end = String(describing: session["endTime"] ?? "")
            let prizes = row["prizes"] as? [[String: Any]] ?? []
            let names = prizes.prefix(3).compactMap { $0["name"] as? String }.joined(separator: "、")
            if !start.isEmpty { log("  \(start) ~ \(end)：\(names)") }
        }
    }

    // MARK: - 总入口

    func run(ids: [String], dryRun: Bool) {
        stopped = false
        dry = dryRun
        log("== \(dryRun ? "只读检查" : "真实执行") · Swift 原生引擎 ==")
        log("  已选任务：\(ids.joined(separator: ", "))")
        activityOffline = false
        lingxiToken = Self.bundledLingxiToken()
        /* v2.19：领券中心/幸运三日签走 onekey/coc3 凭证，不依赖 wx.10086.cn Cookie */
        let nativeOnly = ids.filter { ["voucher", "lucky"].contains($0) }.count == ids.count
        if !nativeOnly {
            guard !cookie.isEmpty else {
                log("  未找到登录 Cookie：请到「我的」导入 HAR / cookie.txt")
                log("  需含 wx.10086.cn 签到页请求（/qwhdhub/api/mark/*）")
                return
            }
            guard validate() else { return }
            detectActivityStatus()
        }
        for id in ids {
            guard active() else { log("  [停止] 已中止"); break }
            switch id {
            case "probe": overview()
            case "sign": sign()
            case "tasks": tasks(attempt: !dryRun)
            case "keepalive": keepalive()
            case "seed": seedRefresh()
            case "game": gameClockIn()
            case "extra": extraActivities()
            case "seckill":
                if activityOffline {
                    skipCount += 1
                    log("  [限时秒杀] 官方公告本月下线，跳过（不计失败）")
                } else { seckillCoupons() }
            case "lucky":
                let seed = SeedService()
                seed.onLog = { [weak self] line in self?.log(line) }
                seed.lucky3()
            case "voucher":
                let v = VoucherService()
                v.onLog = { [weak self] line in self?.log(line) }
                v.run(dry: dryRun)
            case "gold": log("  [AI豆兑换] 需在「价格开关」显式开启，iOS 版不执行兑换写操作")
            case "wed": wedCheckIn()
            default: log("  未知任务 \(id)")
            }
        }
        log("== 结束 · 写请求 \(writes) | 成功 \(okCount) | 跳过 \(skipCount) | 失败 \(failCount) | 网络 \(netCount) ==")
    }
}

/* v2.19：领券中心（GitHub yuriyoung997/cmcc-auto-signin · cmcc_voucher.py 移植）
   touch.10086.cn 双层 base64 + AES-CBC(key=iv=043AOQGK6ykklyZA)，只领免费无门槛券。 */
class VoucherService {
    private static let host = "https://touch.10086.cn"
    private static let key = "043AOQGK6ykklyZA"
    private static let salt = "B3A128FA"
    private static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148/wkwebview leadeon/12.5.7/CMCCIT"
    private static let thresholdWords = ["门槛", "充值", "首充", "续费", "开通", "办理", "助力", "满"]
    private static let paidWords = ["业务券", "元购", "订购"]

    var onLog: ((String) -> Void)?
    private var cookie = ""
    private var phone = ""
    private var province = "591"
    private var city = "0596"

    private func log(_ s: String) { onLog?(s) }

    // MARK: - 封包

    private func aes(_ raw: Data) throws -> Data {
        try AES128CBC(key: Self.key, iv: Self.key).encrypt(raw)
    }

    private func unaes(_ c: Data) throws -> Data {
        try AES128CBC(key: Self.key, iv: Self.key).decrypt(c)
    }

    private func encDouble(_ obj: Any) throws -> String {
        let raw: Data
        if let s = obj as? String { raw = Data(s.utf8) }
        else { raw = try JSONSerialization.data(withJSONObject: obj, options: []) }
        let one = try aes(raw).base64EncodedString()
        return try aes(Data(one.utf8)).base64EncodedString()
    }

    private func decDouble(_ text: String) throws -> String {
        guard let one = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw NSError(domain: "voucher", code: -1, userInfo: [NSLocalizedDescriptionKey: "外层 base64 无效"])
        }
        let oneText = String(data: try unaes(one), encoding: .utf8) ?? ""
        guard let two = Data(base64Encoded: oneText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw NSError(domain: "voucher", code: -1, userInfo: [NSLocalizedDescriptionKey: "内层 base64 无效"])
        }
        return String(data: try unaes(two), encoding: .utf8) ?? ""
    }

    private func md5Data(_ data: Data) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = data.withUnsafeBytes { buf in
            CC_MD5(buf.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest
    }

    /// appsso2.js: HMAC-MD5(key="", SALT+UID+SALT)。空密钥即 64 字节零填充，
    /// 直接手算 ipad/opad，避开 CommonCrypto 不同 SDK 的 CCHmac 常量名差异。
    private func hmacMD5(_ text: String) -> String {
        let zero = [UInt8](repeating: 0, count: 64)
        let ipad = zero.map { $0 ^ 0x36 }
        let opad = zero.map { $0 ^ 0x5c }
        var inner = Data(ipad)
        inner.append(Data(text.utf8))
        let innerDigest = md5Data(inner)
        var outer = Data(opad)
        outer.append(Data(innerDigest))
        return md5Data(outer).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - HTTP

    private func post(_ url: String, _ body: [String: Any], _ headers: [String: String]) throws -> (Data, HTTPURLResponse) {
        guard let u = URL(string: url) else { throw NSError(domain: "voucher", code: -2, userInfo: [NSLocalizedDescriptionKey: "URL 无效"]) }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, resp) = try URLSession.shared.synchronousDataTask(with: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "voucher", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"])
        }
        return (data, http)
    }

    private func json(_ data: Data) throws -> [String: Any] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw NSError(domain: "voucher", code: -4, userInfo: [NSLocalizedDescriptionKey: "响应非 JSON"])
        }
        return o
    }

    // MARK: - 流程

    func run(dry: Bool) {
        log("== 领券中心 · 免费无门槛券 ==")
        /* v2.21：UID 只在一键查（clientaccess）Cookie 里，wxCookie 没有。
           三源回退：运行时一键查 Cookie → bootstrap → 沙盒 onekey.json 原文。 */
        var onekeyCookie = OnekeyAuth.onekeyCookie()
        var uid = OnekeyService.cookieValue(onekeyCookie, key: "UID") ?? ""
        if uid.isEmpty {
            if let boot = BootstrapConfig.onekey?["cookie"] as? String {
                onekeyCookie = boot
                uid = OnekeyService.cookieValue(boot, key: "UID") ?? ""
            }
        }
        if uid.isEmpty, let raw = try? Data(contentsOf: OnekeyService.importURL),
           let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            let c = (j["cookie"] as? String) ?? ((j["onekey"] as? [String: Any])?["cookie"] as? String) ?? ""
            uid = OnekeyService.cookieValue(c, key: "UID") ?? ""
        }
        guard !uid.isEmpty else { log("  领券中心：未找到 UID（需一键查 Cookie）。请重新抓包导入 HAR 或更新 CMCC_BOOTSTRAP"); return }
        log("  领券中心：UID 已就绪")
        if let tpl = BootstrapConfig.onekey?["template"] as? [String: Any] {
            phone = tpl["tel"] as? String ?? ""
            province = tpl["prov"] as? String ?? province
            city = tpl["city"] as? String ?? city
        }
        guard !phone.isEmpty else { log("  领券中心：手机号未就绪"); return }
        do {
            try openSession(uid: uid)
            let rows = try queryCoupons()
            let ready = rows.filter { Self.claimable($0) }
            log("  券池 \(rows.count) 张，免费无门槛待领 \(ready.count) 张")
            if dry {
                log("  [dry] 未领券")
            } else {
                var got = 0
                for row in ready {
                    let name = row["cardName"] ?? "优惠券"
                    do {
                        let r = try receive(row)
                        let code = String(describing: r["retCode"] ?? "")
                        if code == "000000" { got += 1; log("  已领：\(name)") }
                        else if code == "060209" { log("  已领过：\(name)") }
                        else { log("  失败：\(name) \(code) \(r["retMsg"] ?? "")") }
                    } catch { log("  失败：\(name) \(error.localizedDescription)") }
                    Thread.sleep(forTimeInterval: 0.4)
                }
                log("  本次领取成功 \(got) 张")
            }
        } catch {
            log("  领券中心失败：\(error.localizedDescription)")
        }
    }

    private func openSession(uid: String) throws {
        let device: [String: Any] = [
            "sb": "apple", "sn": "iPhone11,6", "osType": "ios",
            "packageName": "cn.10086.app",
            "imei": "A1C862F4CC5F41BCA26D692E5218C1D",
            "loginProvince": province, "loginCity": city
        ]
        let plain: [String: Any] = [
            "UID": uid, "sign": hmacMD5(Self.salt + uid + Self.salt), "deviceInfo": device
        ]
        let data = try JSONSerialization.data(withJSONObject: plain, options: [])
        let enc = try aes(data).base64EncodedString()
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let (body, http) = try post(
            Self.host + "/i/v1/cust/initMessage?\(ts)",
            ["data": enc, "channel": "12"],
            ["accept": "*/*", "content-type": "application/json; charset=UTF-8",
             "origin": Self.host, "user-agent": Self.ua,
             "referer": Self.host + "/i/mobile/mycoupons.html"]
        )
        let r = try json(body)
        let code = String(describing: r["retCode"] ?? "")
        guard code == "000000" else {
            /* v2.20：实测旧 UID 会返回 retCode 999999，属引导凭证过期，不是接口故障 */
            let stale = (code == "999999")
            throw NSError(domain: "voucher", code: -5,
                          userInfo: [NSLocalizedDescriptionKey:
                            stale ? "领券登录态已失效：请重新抓包导入 HAR 或更新 CMCC_BOOTSTRAP（initMessage \(code)）"
                                  : "initMessage \(code) \(r["retMsg"] ?? "")"])
        }
        let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        let sid = OnekeyService.cookieValue(setCookie, key: "jsessionid-cmcc") ?? ""
        guard !sid.isEmpty else {
            throw NSError(domain: "voucher", code: -6,
                          userInfo: [NSLocalizedDescriptionKey: "initMessage 未下发 jsessionid-cmcc"])
        }
        cookie = "jsessionid-cmcc=\(sid)"
    }

    private func msgId() throws -> String {
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let tail = String(format: "%012d", Int.random(in: 0..<999_999_999))
        return try encDouble("\(ts)\(tail)")
    }

    private func queryCoupons() throws -> [[String: Any]] {
        let inParam = try encDouble([
            "busiType": "jx", "areaCode": province, "channelId": "11",
            "loginNo": phone, "loginType": "0", "isQuality": "0",
            "obtainBusi": "lqzx", "recommendChannel": "11"
        ])
        let seg = try encDouble(phone)
        let mid = try msgId()
        let (body, _) = try post(
            Self.host + "/i/v1/cust/couponQry/\(seg)",
            ["inParam": inParam, "msgId": mid],
            apiHeaders()
        )
        let r = try json(body)
        let code = String(describing: r["retCode"] ?? "")
        guard code == "000000" else {
            throw NSError(domain: "voucher", code: -7,
                          userInfo: [NSLocalizedDescriptionKey: "couponQry \(code) \(r["retMsg"] ?? "")"])
        }
        guard let out = (r["data"] as? [String: Any])?["outParam"] as? String else { return [] }
        guard let decoded = try? decDouble(out),
              let obj = (try? JSONSerialization.jsonObject(with: Data(decoded.utf8))) as? [String: Any] else { return [] }
        var rows: [[String: Any]] = []
        for group in obj["busiData"] as? [[String: Any]] ?? [] {
            for item in group["batchInfo"] as? [[String: Any]] ?? [] {
                rows.append([
                    "batchID": item["batchID"] ?? "",
                    "cardName": item["cardName"] ?? "",
                    "cardInfo": item["cardInfo"] ?? "",
                    "obtainEffTime": item["obtainEffTime"] ?? "",
                    "obtainExpTime": item["obtainExpTime"] ?? "",
                    "userObtainNum": item["userObtainNum"] ?? "0"
                ])
            }
        }
        return rows
    }

    private func receive(_ row: [String: Any]) throws -> [String: Any] {
        let inParam = try encDouble([
            "loginNo": phone, "loginType": "0", "channelId": "11",
            "oprType": "2", "batchID": row["batchID"] ?? "",
            "areaCode": "100", "payCode": "11"
        ])
        let seg = try encDouble(phone)
        let mid = try msgId()
        let (body, _) = try post(
            Self.host + "/i/v1/cust/couponReceive/\(seg)",
            ["inParam": inParam, "msgId": mid],
            apiHeaders()
        )
        return try json(body)
    }

    private func apiHeaders() -> [String: String] {
        return [
            "accept": "application/json, text/javascript, */*; q=0.01",
            "content-type": "application/json; charset=UTF-8",
            "origin": Self.host, "user-agent": Self.ua,
            "referer": Self.host + "/i/mobile/vouchercent.html",
            "x-requested-with": "XMLHttpRequest"
        ]
    }

    private static func claimable(_ row: [String: Any]) -> Bool {
        guard let id = row["batchID"] as? String, !id.isEmpty else { return false }
        let text = "\(row["cardName"] ?? "") \(row["cardInfo"] ?? "")"
        if paidWords.contains(where: { text.contains($0) }) { return false }
        let cleaned = text.replacingOccurrences(of: "无门槛", with: "")
        if thresholdWords.contains(where: { cleaned.contains($0) }) { return false }
        let stamp = {
            let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss"; return f.string(from: Date())
        }()
        if let eff = row["obtainEffTime"] as? String, !eff.isEmpty, eff > stamp { return false }
        if let exp = row["obtainExpTime"] as? String, !exp.isEmpty, exp < stamp { return false }
        return (Int("\(row["userObtainNum"] ?? "0")") ?? 0) == 0
    }
}
