//
//  SeedService.swift
//  CmccSignApp iOS — AI豆苗养成记（dev.coc.10086.cn/coc3）原生闭环
//
//  抓包证据：ProxyPin12-5_16_52_23.har
//  1) POST /coc3/gr/login/ssoRights/userLoginV2  ticket(SSO 的 JSESSIONID 串) → phone token
//  2) 所有业务请求带 phone: <token> 头（不是 cookie）
//  3) getSlgCreditsHomePage → slgTaskListId / unreceivedCreditsVOList
//  4) getGrowthTaskList → 成长任务，visit 浏览任务领阳光值
//  5) getTaskSignInfo / accumulateSign → 每日累计签到
//  6) getGrowthBubble → 领取待领气泡奖励
//

import Foundation

struct SeedAuth {
    /// 由 Bridge 注入：从 SSOService.appSessionToken 取 SSO 登录 ticket
    static var ticketBlock: (() -> String)?
    static var ticket: String { ticketBlock?() ?? "" }
}

class SeedService {
    static let base = "https://dev.coc.10086.cn"
    static let act = "/coc3/coc3-market-activity"
    static let activityId = 17692
    static let channel = "P00000114612"
    static let signTaskId = 3115
    // v2.19：GitHub 活跃项目 cmcc_coc.py 的幸运三日签（taskId 3157，不抽奖）
    static let luckyTaskId = 3157
    static let luckyChannel = "P00000050508"
    static let luckyReferer = base + "/coc3/canvas/rightsmarket-h5-canvas/online/26xysrqtybld?channelId=" + luckyChannel
    static let referer = base + "/coc3/canvas/rightsmarket-h5-canvas/online/2026dmycj?channelCode=" + channel
    /* v2.18：对齐活跃项目 yuriyoung997/cmcc-auto-signin 的 taskType 分级 */
    static let taskVisit = 1
    static let taskShare = 2
    static let skipNote: [Int: String] = [
        3: "订购/办理", 4: "领福袋/福利社", 5: "关注公众号", 6: "好友助力",
        15: "AI豆订购", 16: "消费满额"
    ]
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148/wkwebview leadeon/12.5.8/CMCCIT"

    var onLog: ((String) -> Void)?
    private var token = ""      // phone 头（加密手机号）
    private var refreshToken = ""
    private var stopped = false
    private var dry = false
    private var okCount = 0
    private var failCount = 0
    private var skipCount = 0

    func stop() { stopped = true }
    private func log(_ s: String) { onLog?(s) }
    private func active() -> Bool { !stopped }

    // MARK: - HTTP

    /// userLoginV2 用 json body，其他业务用同样的 header 模板
    private func headers(_ ref: String = referer) -> [String: String] {
        var h: [String: String] = [
            "Accept": "application/json, text/plain, */*",
            "Content-Type": "application/json;charset=utf-8",
            "Origin": Self.base,
            "Referer": ref,
            "User-Agent": Self.ua,
            "Accept-Language": "zh-CN,zh-Hans;q=0.9",
            "sec-fetch-site": "same-origin",
            "sec-fetch-mode": "cors",
            "sec-fetch-dest": "empty"
        ]
        if !token.isEmpty { h["phone"] = token }
        return h
    }

    private func req(_ path: String, _ body: [String: Any] = [:], ref: String = referer) -> [String: Any] {
        guard let u = URL(string: path.hasPrefix("http") ? path : Self.base + path) else { return [:] }
        var r = URLRequest(url: u)
        r.httpMethod = "POST"
        r.timeoutInterval = 20
        for (k, v) in headers(ref) { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        do {
            let (data, resp) = try URLSession.shared.synchronousDataTask(with: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                failCount += 1
                log("  [fail] \(path.lastPathComponent) HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
                return [:]
            }
            guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                failCount += 1
                log("  [fail] \(path.lastPathComponent) 非 JSON")
                return [:]
            }
            return j
        } catch {
            failCount += 1
            log("  [fail] \(path.lastPathComponent) \(error.localizedDescription)")
            return [:]
        }
    }

    private func resultCode(_ o: [String: Any]) -> Bool {
        if let c = o["resultCode"] as? NSNumber, c.intValue == 0 { return true }
        if let c = o["code"] as? String, c == "0" { return true }
        // 领取类接口 data 也可能是 null，只要没报错就算成功
        return !o.isEmpty && o["resultCode"] == nil && o["code"] == nil
    }

    private func data(_ o: [String: Any]) -> [String: Any] { o["data"] as? [String: Any] ?? [:] }
    private func dataArr(_ o: [String: Any]) -> [[String: Any]] { o["data"] as? [[String: Any]] ?? [] }

    // MARK: - 登录：ticket → phone token

    private func login() -> Bool {
        let ticket = SeedAuth.ticket
        guard !ticket.isEmpty else {
            log("  AI豆苗：SSO ticket 未就绪，请先完成一键登录/自动续期")
            return false
        }
        let body: [String: Any] = [
            "ticket": ticket,
            "ticketType": 11,
            "businessType": "RIGHTS_MARKET",
            "wxoaType": "", "m1": "", "m2": "", "s1": "", "s2": "", "from": "",
            "jsid": ticket
        ]
        let r = req("/coc3/gr/login/ssoRights/userLoginV2", body)
        guard resultCode(r) else {
            let m = "\(r["message"] ?? r["msg"] ?? "未知")"
            log("  AI豆苗登录失败：\(m)")
            if m.contains("过期") || (r["code"] as? String) == "40006" {
                log("  → ticket 已失效：先点「一键登录/一键查」触发现签续期（会自动更新票据）；仍失败再到「我的 → 保险库」粘贴 coc3_ticket 或更新 CMCC_BOOTSTRAP secret")
            }
            return false
        }
        let d = data(r)
        token = d["token"] as? String ?? ""
        refreshToken = d["refreshToken"] as? String ?? ""
        guard !token.isEmpty else { log("  AI豆苗登录：未下发 phone token"); return false }
        let mask = d["mobileMask"] as? String ?? ""
        log("  AI豆苗登录成功\(mask.isEmpty ? "" : " · \(mask)")")
        return true
    }

    // MARK: - 主流程

    func refresh() {
        stopped = false
        log("== AI豆苗养成记 · 原生闭环 ==")
        guard login() else { return }

        // 1) 成长值
        let gv = req(Self.act + "/api/activity/slgCredits/queryGrowthValue", ["activityId": Self.activityId])
        let growth = (data(gv)["growthValue"] as? NSNumber)?.intValue ?? 0
        log("  当前成长值 \(growth)")

        // 2) 主页 → slgTaskListId + 待领气泡
        let home = req(Self.act + "/api/activity/slgCredits/getSlgCreditsHomePage", ["activityId": Self.activityId])
        let hd = data(home)
        let listId = (hd["slgTaskListId"] as? NSNumber)?.intValue ?? 0
        let rewards = hd["unreceivedCreditsVOList"] as? [[String: Any]] ?? []
        log("  待领气泡 \(rewards.count) 个")

        // 3) 领气泡奖励
        if !dry {
            for rw in rewards {
                guard active() else { break }
                let rid = rw["recordId"] ?? NSNull()
                let b: [String: Any] = [
                    "activityId": Self.activityId,
                    "creditsRecordId": rid,
                    "referer": "wdqy&2026dmycj",
                    "channelNo": Self.channel
                ]
                let rr = req(Self.act + "/api/activity/slgCredits/getGrowthBubble", b)
                if resultCode(rr) { okCount += 1; log("  领取气泡成功：\(rw["showName"] ?? "阳光值")") }
                else { failCount += 1 }
            }
        } else { skipCount += rewards.count }

        // 4) 成长任务：visit 未完成项
        if listId > 0 {
            let tl = req(Self.act + "/cmpp-manage/task/getGrowthTaskList", ["taskListId": listId])
            let tasks = dataArr(tl)
            log("  成长任务 \(tasks.count) 项")
            var didTask = 0
            for (idx, t) in tasks.enumerated() {
                guard active() else { break }
                let tid = (t["taskId"] as? NSNumber)?.intValue ?? 0
                let isFinish = (t["isFinish"] as? NSNumber)?.intValue ?? 0
                let tt = (t["taskType"] as? NSNumber)?.intValue ?? 0
                let url = t["unfinishRedirectUrl"] as? String ?? ""
                let title = t["taskMainTitle"] as? String ?? "任务 \(tid)"
                if tid <= 0 || isFinish == 1 { continue }
                // 付费/关注/助力/订购类一律跳过，不做有真实副作用的动作
                if let note = Self.skipNote[tt] { skipCount += 1; log("  跳过[\(note)]：\(title)"); continue }
                // visitUrl 用任务自带跳转页 slug；没有则用活动页 slug（抓包验证可用）
                let (rawSlug, ch) = Self.parseRedirect(url)
                let slug = rawSlug.isEmpty ? "2026dmycj" : rawSlug
                let isShare = (tt == Self.taskShare)
                let act = isShare ? "分享" : "浏览"
                if dry { skipCount += 1; log("  [dry] \(act) \(slug)"); continue }
                if idx > 0 { Thread.sleep(forTimeInterval: Double.random(in: 1.2...2.5)) } // 限频，避免「访问过于频繁」
                let b: [String: Any] = [
                    "channelCode": isShare ? Self.channel : ch,
                    "visitUrl": slug, "taskId": tid
                ]
                let vr = req(Self.act + (isShare ? "/cmpp-manage/task/share" : "/cmpp-manage/task/visit"), b, ref: Self.referer)
                if resultCode(vr) && (vr["data"] == nil || (vr["data"] as? String ?? "").isEmpty) {
                    okCount += 1; didTask += 1; log("  \(act)成功：\(title)")
                } else {
                    failCount += 1
                    let detail = vr["data"] as? String ?? vr["msg"] as? String ?? ""
                    log("  \(act)：\(detail.isEmpty ? "未成功" : detail)")
                }
            }
            log("  任务完成 \(didTask) 项")
        }

        // 5) 每日累计签到
        let si = req(Self.act + "/cmpp-manage/task/getTaskSignInfo",
                     ["taskId": Self.signTaskId, "needQyCredits": 1, "needLimit": 0])
        let sd = data(si)
        let acc = (sd["accumulateCount"] as? NSNumber)?.intValue ?? 0
        log("  累计签到 \(acc) 天")
        if !dry && active() {
            let jsid = Self.jsidFromTicket(SeedAuth.ticket)
            var b: [String: Any] = [
                "taskId": Self.signTaskId,
                "channelCode": Self.channel,
                "needLimit": 0,
                "wtAc": "P00000068367_"
            ]
            if !jsid.isEmpty { b["wtAcId"] = jsid }
            let ar = req(Self.act + "/cmpp-manage/task/accumulateSign", b)
            if resultCode(ar) {
                okCount += 1
                let awards = (ar["data"] as? [[String: Any]] ?? []).compactMap { $0["awardName"] as? String }
                log("  签到成功\(awards.isEmpty ? "" : " · " + awards.joined(separator: "/"))")
            } else {
                failCount += 1
                log("  签到：\(ar["msg"] ?? "今日已签或条件不满足")")
            }
        } else { skipCount += 1 }

        /* v2.18：签到本身也会产生阳光值气泡，签到后重拉一次再领（对齐活跃项目 run()） */
        let home2 = req(Self.act + "/api/activity/slgCredits/getSlgCreditsHomePage", ["activityId": Self.activityId])
        let rewards2 = (data(home2)["unreceivedCreditsVOList"] as? [[String: Any]] ?? []).filter { rw in
            !rewards.contains { String(describing: $0["recordId"]) == String(describing: rw["recordId"]) }
        }
        if !dry {
            for rw in rewards2 {
                guard active() else { break }
                let b: [String: Any] = [
                    "activityId": Self.activityId,
                    "creditsRecordId": rw["recordId"] ?? NSNull(),
                    "referer": "wdqy&2026dmycj", "channelNo": Self.channel
                ]
                if resultCode(req(Self.act + "/api/activity/slgCredits/getGrowthBubble", b)) {
                    okCount += 1; log("  领取签到气泡：\(rw["showName"] ?? "阳光值")")
                }
            }
        }

        let growthAfter = (data(req(Self.act + "/api/activity/slgCredits/queryGrowthValue", ["activityId": Self.activityId]))["growthValue"] as? NSNumber)?.intValue ?? 0
        log("  阳光值 \(growth) → \(growthAfter)")
        log("== 结束 · 成功 \(okCount) | 跳过 \(skipCount) | 失败 \(failCount) ==")
    }

    // MARK: - v2.19 幸运三日签（独立于 AI豆苗签到，同为 coc3 phone 头鉴权）

    func lucky3() {
        stopped = false
        log("== 幸运三日签 · 正在执行签到（原生直连） ==")
        guard login() else { return }
        let info = req(Self.act + "/cmpp-manage/task/getTaskSignInfo",
                       ["taskId": Self.luckyTaskId, "needLimit": 0], ref: Self.luckyReferer)
        let d = data(info)
        let signedNum = (d["signToday"] as? NSNumber)?.boolValue ?? false
        let signedBool = (d["signToday"] as? Bool) ?? false
        let signed = signedNum || signedBool
        let acc = (d["accumulateCount"] as? NSNumber)?.intValue ?? 0
        let limited = (d["limitCount"] as? NSNumber)?.boolValue ?? false
        log("  今日已签：\(signed) · 累签 \(acc) 天")
        if signed {
            log("  今日已签，跳过")
            return
        }
        if limited {
            log("  服务端提示已达签到上限，跳过")
            return
        }
        if dry {
            log("  [dry] 今日未签，本应签到一次")
            return
        }
        var body: [String: Any] = [
            "taskId": Self.luckyTaskId,
            "channelCode": Self.luckyChannel,
            "needLimit": 0,
            "wtAc": Self.luckyChannel + "_"
        ]
        let jsid = Self.jsidFromTicket(SeedAuth.ticket)
        body["wtAcId"] = jsid.isEmpty ? UUID().uuidString : jsid
        let r = req(Self.act + "/cmpp-manage/task/accumulateSign", body, ref: Self.luckyReferer)
        if resultCode(r) {
            okCount += 1
            let awards = (r["data"] as? [[String: Any]] ?? []).compactMap { $0["awardName"] as? String }
            log("  幸运三日签成功\(awards.isEmpty ? "" : " · " + awards.joined(separator: "/"))")
        } else {
            failCount += 1
            log("  幸运三日签：\(r["msg"] ?? r["message"] ?? "未成功")")
        }
        log("== 幸运三日签结束 · 成功 \(okCount) | 失败 \(failCount) ==")
    }

    // MARK: - 工具

    /// 从 unfinishRedirectUrl 提取 pageKey(path 末段) 与 channelCode
    private static func parseRedirect(_ s: String) -> (String, String) {
        guard let u = URL(string: s) else { return ("", "") }
        let last = u.pathComponents.filter { $0 != "/" }.last ?? ""
        var ch = ""
        if let q = u.query {
            for p in q.components(separatedBy: "&") {
                let kv = p.components(separatedBy: "=")
                if kv.count >= 2, kv[0] == "channelCode" { ch = kv[1] }
            }
        }
        return (last, ch.isEmpty ? Self.channel : ch)
    }

    /// ticket 里的 JSESSIONID 值 → wtAcId（抓包证据：userLoginV2 的 jsid 与 accumulateSign 的 wtAcId 相同）
    private static func jsidFromTicket(_ t: String) -> String {
        for seg in t.components(separatedBy: ";") {
            let p = seg.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("JSESSIONID=") { return String(p.dropFirst("JSESSIONID=".count)) }
        }
        return ""
    }
}

private extension String {
    var lastPathComponent: String { (self as NSString).lastPathComponent }
}
