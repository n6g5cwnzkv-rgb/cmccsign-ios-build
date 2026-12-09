//
//  MarketService.swift
//  UnicomSignApp — 权益超市（任务 / 抽奖 / 领奖 / 惊喜权益）
//  接口来源：中国联通_v1.2.3Surprise 生产脚本 + cu-tools + HAR
//  全部凭证只保留在设备沙盒，Bearer token 运行时内存态。
//

import Foundation
import CryptoKit

final class MarketService {
    private let sess = UnicomSession.shared
    private static let api = "https://backward.bol.wo.cn/prod-api"
    private static let marketUA = "Dalvik/2.1.0 (Linux; U; Android 12; Mi 10 Pro MIUI/21.11.3);unicom{version:android@11.0802}"
    private static let referer = "https://contact.bol.wo.cn/market"
    private var token = ""
    private var loginId = ""

    private func log(_ line: String) { sess.log(line) }

    // MARK: - 鉴权链：ticket → Bearer token
    /// 用 ecs_token 走 openPlatLineNew 拿 302 Location 里的 ticket
    private func fetchTicket() -> String {
        let ecs = sess.ecsToken
        guard !ecs.isEmpty else {
            log("[权益超市] 缺 ecs_token，请先一键查刷新票据")
            return ""
        }
        let to = "https://contact.bol.wo.cn/market"
        let u = "https://m.client.10010.com/mobileService/openPlatform/openPlatLineNew.htm?to_url=" +
            to.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let r = sess.request("GET", u,
                             headers: ["Cookie": "ecs_token=\(ecs)",
                                       "User-Agent": Self.marketUA],
                             follow: false)
        // URLSession 默认跟随 302；从最终 URL 或从 Location 头取 ticket
        var ticket = UCrypto.firstMatch("[?&]ticket=([^&\\s]+)", in: r.body)
        if ticket.isEmpty {
            ticket = UCrypto.firstMatch("[?&]ticket=([^&\\s]+)", in: r.headers["Location"] ?? "")
        }
        if ticket.isEmpty {
            log("[权益超市] 取 ticket 失败 HTTP\(r.status)")
        }
        return ticket
    }

    private func jwtLoginId(_ token: String) -> String {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return "" }
        var p = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = p.count % 4
        if pad > 0 { p += String(repeating: "=", count: 4 - pad) }
        guard let d = Data(base64Encoded: p),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return "" }
        return "\(o["loginId"] ?? "")"
    }

    private func ensureToken() -> Bool {
        if !token.isEmpty { return true }
        let ticket = fetchTicket()
        guard !ticket.isEmpty else { return false }
        let u = Self.api + "/auth/marketUnicomLogin?ticket=" + ticket
        let r = sess.request("POST", u, headers: [
            "User-Agent": Self.marketUA,
            "Connection": "Keep-Alive"
        ])
        guard let j = r.json as? [String: Any], "\(j["code"] ?? "")" == "200",
              let d = j["data"] as? [String: Any],
              let t = d["token"] as? String, !t.isEmpty else {
            log("[权益超市] userToken 获取失败 \(r.body.prefix(140))")
            return false
        }
        token = t
        loginId = jwtLoginId(t)
        log("[权益超市] 鉴权成功 loginId=\(loginId.isEmpty ? "-" : loginId)")
        return true
    }

    // MARK: - 签名头（奖品池 / 抽奖接口必需）
    private func signedHeaders(_ query: String, _ body: String = "{}") -> [String: String] {
        var h: [String: String] = [:]
        guard !loginId.isEmpty else { return h }
        let secret = md5("al:ak:\(loginId)")
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let msg = loginId + secret + nonce + query + body
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: key)
        let sig = Data(mac).base64EncodedString()
        h["X-User-Id"] = loginId
        h["X-Nonce"] = nonce
        h["X-Timestamp"] = String(Int(Date().timeIntervalSince1970 * 1000))
        h["X-Signature"] = sig
        h["Content-Type"] = "application/json"
        return h
    }

    private func md5(_ s: String) -> String {
        let d = Data(Insecure.MD5.hash(data: Data(s.utf8)))
        return d.map { String(format: "%02x", $0) }.joined()
    }

    private func authHeaders() -> [String: String] {
        return [
            "Authorization": "Bearer \(token)",
            "User-Agent": Self.marketUA,
            "Content-Type": "application/json",
            "X-Requested-With": "com.sinovatech.unicom.ui",
            "Origin": "https://contact.bol.wo.cn",
            "Referer": Self.referer
        ]
    }

    private func postJSON(_ path: String, query: String = "",
                          body: [String: Any] = [:],
                          signed: Bool = false) -> [String: Any] {
        var h = authHeaders()
        var json = "{}"
        if let d = try? JSONSerialization.data(withJSONObject: body, options: []),
           let s = String(data: d, encoding: .utf8) { json = s }
        if signed { for (k, v) in signedHeaders(query, json) { h[k] = v } }
        let r = sess.request("POST", Self.api + path + (query.isEmpty ? "" : "?" + query),
                             json: body, headers: h)
        guard let j = r.json as? [String: Any] else {
            log("[权益超市] 非 JSON \(path) HTTP\(r.status)")
            return [:]
        }
        return j
    }

    // MARK: - 任务：浏览 / 分享
    private func doTasks() -> Int {
        let ecs = sess.ecsToken
        guard !ecs.isEmpty else { return 0 }
        let u = Self.api + "/promotion/activityTask/getAllActivityTasks?activityId=12"
        let r = sess.request("GET", u, headers: [
            "Authorization": "Bearer \(token)",
            "User-Agent": Self.marketUA,
            "Origin": "https://contact.bol.wo.cn",
            "Referer": "https://contact.bol.wo.cn/",
            "Cookie": "ecs_token=\(ecs)"
        ])
        guard let j = r.json as? [String: Any], "\(j["code"] ?? "")" == "200",
              let d = j["data"] as? [String: Any],
              let tasks = d["activityTaskUserDetailVOList"] as? [[String: Any]] else {
            log("[权益超市] 任务列表读取失败")
            return 0
        }
        var done = 0
        for t in tasks {
            let name = "\(t["name"] ?? "任务")"
            if name.contains("购买") || name.contains("秒杀") { continue }
            let trigger = Int("\(t["triggerTime"] ?? "0")") ?? 0
            let triggered = Int("\(t["triggeredTime"] ?? "0")") ?? 0
            if triggered >= trigger { continue }
            let key = "\(t["param1"] ?? "")"
            guard !key.isEmpty else { continue }
            var path = ""
            if name.contains("浏览") || name.contains("查看") {
                path = "/promotion/activityTaskShare/checkView?checkKey=" + key
            } else if name.contains("分享") {
                path = "/promotion/activityTaskShare/checkShare?checkKey=" + key
            }
            if path.isEmpty { continue }
            let rr = sess.request("POST", Self.api + path, json: [:], headers: authHeaders())
            if let jj = rr.json as? [String: Any], "\(jj["code"] ?? "")" == "200" {
                done += 1
                log("[权益超市] ✓ \(name)")
            }
        }
        return done
    }

    // MARK: - 抽奖
    private func raffle() -> Int {
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        let q1 = "id=12&timeVerRan=\(ts)"
        let pool = postJSON("/promotion/home/raffleActivity/prizeList",
                            query: q1, signed: true)
        guard "\(pool["code"] ?? "")" == "200",
              let list = pool["data"] as? [[String: Any]] else {
            log("[权益超市] 奖品池读取失败")
            return 0
        }
        var hot = 0
        for p in list {
            let name = "\(p["name"] ?? "")"
            let daily = Int("\(p["dailyPrizeLimit"] ?? "0")") ?? 0
            let prob = Double("\(p["probability"] ?? "0")") ?? 0
            if daily > 0 && prob > 0,
               ["月卡", "月会员", "月度", "VIP月", "一个月", "周卡"].contains(where: { name.contains($0) }),
               !name.contains("5G宽视界"), !name.contains("沃视频") {
                hot += 1
            }
        }
        log("[权益超市] 奖品池 \(list.count) 项，放水 \(hot) 项")
        let q2 = "id=12&channel=unicomTab&timeVerRan=\(ts)"
        let cnt = postJSON("/promotion/home/raffleActivity/getUserRaffleCountExt",
                           query: q2, signed: true)
        var times = 0
        if let d = cnt["data"] {
            if let n = d as? Int { times = n }
            else if let dd = d as? [String: Any] {
                times = Int("\(dd["raffleCount"] ?? "0")") ?? 0
            }
        }
        guard times > 0 else { log("[权益超市] 无抽奖次数"); return 0 }
        var wins = 0
        for _ in 0..<times {
            let r = postJSON("/promotion/home/raffleActivity/userRaffle",
                             query: q2, signed: true)
            if "\(r["code"] ?? "")" == "200" {
                wins += 1
                let d = r["data"] as? [String: Any] ?? [:]
                let pname = "\(d["prizesName"] ?? "")"
                if !pname.isEmpty && !pname.contains("谢谢参与") {
                    log("[权益超市] 🎉 \(pname)")
                }
            }
        }
        return wins
    }

    // MARK: - 惊喜权益（YOUCHOICEONE）
    private func currentTime() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-M-d"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    private func surprise() -> String {
        let perm = postJSON("/market/contactVip/selectInfo/v2?vipType=0")
        let rawInfo: [String: Any]? = {
            if let l = perm["data"] as? [[String: Any]] { return l.first }
            return perm["data"] as? [String: Any]
        }()
        guard "\(perm["code"] ?? "")" == "200",
              let info = rawInfo,
              Int("\(info["state"] ?? "0")") == 1 else {
            log("[惊喜权益] 非优享会员或权限查询失败，跳过")
            return "非优享会员"
        }
        let cycle = "\(info["cycleStartTime"] ?? "")"
        var actBody: [String: Any] = [
            "majorId": 3,
            "subCodeList": ["COMMUNICATE_GOODS", "YOUCHOICEONE"],
            "currentTime": currentTime(),
            "withUserStatus": 1
        ]
        if !cycle.isEmpty { actBody["cycleStartTime"] = cycle }
        let acts = postJSON("/promotion/activity/roll/getActivitiesDetail/v2", body: actBody)
        guard let list = acts["data"] as? [[String: Any]] else {
            log("[惊喜权益] 活动列表为空")
            return "活动未开放"
        }
        var parts: [String] = []
        for (code, label) in [("YOUCHOICEONE", "权益特权"),
                              ("COMMUNICATE_GOODS", "通讯特权")] {
            guard let act = list.first(where: { "\($0["activityCode"] ?? "")" == code }) else {
                continue
            }
            let times = Int("\(act["userAvailableTimes"] ?? "0")") ?? 0
            if times <= 0 {
                log("[\(label)] 本周期已领，跳过")
                continue
            }
            let got = surpriseClaim(act, label)
            parts.append(got > 0 ? "\(label)领取 \(got) 份" : "\(label)本场暂无可领")
        }
        return parts.isEmpty ? "两项特权本周期均已领" : parts.joined(separator: " · ")
    }

    private func surpriseClaim(_ act: [String: Any], _ label: String) -> Int {
        if Int("\(act["isUnlock"] ?? "0")") != 1,
           let details = act["detailList"] as? [[String: Any]],
           let first = details.first,
           Int("\(first["isSurprise"] ?? "0")") == 1 {
            let ts = String(Int(Date().timeIntervalSince1970 * 1000))
            let nonce = UCrypto.randomAlnum(12)
            let q = "xbsosjl=\(nonce)&timeVerRan=\(ts)&diceid=\(loginId)"
            let body: [String: Any] = [
                "timeVerRan": ts,
                "mobile": sess.mobile,
                "id": first["id"] ?? "",
                "activityId": first["activityId"] ?? act["activityId"] ?? ""
            ]
            let u = postJSON("/promotion/activity/roll/unlock/surpriseInterest",
                             query: q, body: body)
            if "\(u["code"] ?? "")" == "200" {
                log("[\(label)] 惊喜位已解锁")
            }
        }
        guard var details = act["detailList"] as? [[String: Any]] else { return 0 }
        details.sort { a, b in
            let ai = Int("\(a["isSurprise"] ?? "0")") ?? 0
            let bi = Int("\(b["isSurprise"] ?? "0")") ?? 0
            if ai != bi { return ai > bi }
            return false
        }
        let aid = "\(act["activityId"] ?? "")"
        var got = 0
        for item in details {
            guard Int("\(item["status"] ?? "0")") != 3 else { continue }
            let left = Int("\(item["leftQuantity"] ?? "0")") ?? 0
            if left <= 0 { continue }
            let body: [String: Any] = [
                "channelId": item["channelId"] ?? "",
                "activityId": aid,
                "productId": item["id"] ?? "",
                "productCode": item["productCode"] ?? "",
                "currentTime": currentTime(),
                "accountType": item["accountType"] ?? "4"
            ]
            let r = postJSON("/promotion/activity/roll/receiveRightsVip", body: body)
            if "\(r["code"] ?? "")" == "200" {
                got += 1
                log("[\(label)] ✓ \(item["name"] ?? "权益")")
            }
        }
        return got
    }

    // MARK: - 入口
    func run() -> [String: Any] {
        guard ensureToken() else {
            return ["ok": false, "msg": "权益超市鉴权失败：请先一键查刷新 ecs_token"]
        }
        let done = doTasks()
        let wins = raffle()
        let s = surprise()
        var parts: [String] = []
        if done > 0 { parts.append("任务 \(done) 项") }
        if wins > 0 { parts.append("抽奖 \(wins) 次") }
        parts.append(s)
        let msg = parts.joined(separator: " · ")
        return ["ok": done > 0 || wins > 0 || !s.hasPrefix("非优享"), "msg": msg]
    }
}
