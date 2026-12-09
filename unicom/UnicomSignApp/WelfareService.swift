//
//  WelfareService.swift
//  UnicomSignApp — 福利商城九宫格 / 好运开转
//  协议对齐 中国联通_v1.2.5WelfareLite：独立 iOS 设备指纹会话 + 同 reqSeq 查结果
//

import Foundation

final class WelfareService {
    private let sess = UnicomSession.shared
    private static let base = "https://activity.10010.com/welfare-mall-front/ninePalaceGrid"
    private static let iosAppId =
        "86b8be06f56ba55e9fa7dff134c6b16c62ca7f319da4a958dd0afa0bf9f36f1daa9922869a8d" +
        "2313b6f2f9f3b57f2901f0021c4575e4b6949ae18b7f6761d465c12321788dcd980aa1a641789" +
        "d1188bb"
    private static let iosVersion = "iphone_c@11.0503"
    private static let iosUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1_2 like Mac OS X) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 " +
        "unicom{version:iphone_c@11.0503}"
    private static let h5UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) unicom{version:iphone_c@13.0100};ltst;OSVersion/27.0"
    private static let drawInterval: TimeInterval = 12
    private static let resultWait: TimeInterval = 3
    private static let maxQueries = 4

    private var iosCookie = ""

    private func log(_ line: String) { sess.log(line) }

    private func compactJSON(_ obj: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    private func code(of body: Any?) -> String {
        guard let d = body as? [String: Any] else { return "" }
        return "\(d["code"] ?? "")"
    }

    private func resdata(_ body: Any?, _ action: String) -> [String: Any] {
        guard let d = body as? [String: Any], let data = d["resdata"] as? [String: Any] else {
            return [:]
        }
        return data
    }

    // MARK: - 独立 iOS 会话

    private func iosLogin() -> Bool {
        guard !sess.token.isEmpty else {
            log("[福利商城] 缺少 token_online，请先登录")
            return false
        }
        let tid = UCrypto.randomAlnum(32)
        var ck = sess.cookie
        let extras = [
            "TOKENID_COOKIE=chinaunicom-" + tid,
            "UNICOM_TOKENID=" + tid,
            "sdkuuid=" + tid
        ]
        ck = ck.isEmpty ? extras.joined(separator: "; ") : ck + "; " + extras.joined(separator: "; ")

        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let form: [String: String] = [
            "token_online": sess.token,
            "reqtime": f.string(from: Date()),
            "appId": Self.iosAppId,
            "version": Self.iosVersion,
            "step": "bindlist",
            "isFirstInstall": "0",
            "deviceModel": "iPhone14,6",
            "uniqueIdentifier": "ios" + tid
        ]
        let r = sess.request("POST",
                             "https://m.client.10010.com/mobileService/onLine.htm",
                             form: form,
                             headers: ["User-Agent": Self.iosUA],
                             cookieOverride: ck)
        guard code(of: r.json) == "0" else {
            log("[福利商城] iOS 会话登录失败 \(r.body.prefix(160))")
            return false
        }
        var finalCookie = ck
        if let d = r.json as? [String: Any], let ecs = d["ecs_token"] as? String, !ecs.isEmpty {
            if !finalCookie.contains("ecs_token=") {
                finalCookie += "; ecs_token=" + ecs
            }
        }
        iosCookie = finalCookie
        log("[福利商城] iOS 设备指纹会话就绪")
        return true
    }

    private func welfareAPI(_ action: String, _ payload: [String: Any],
                            allow: Set<String>) -> [String: Any]? {
        let pairs = ["params": compactJSON(payload)]
        let headers = [
            "User-Agent": Self.h5UA,
            "Accept": "application/json, text/plain, */*",
            "Content-Type": "application/x-www-form-urlencoded",
            "Origin": "https://img.client.10010.com",
            "Referer": "https://img.client.10010.com/"
        ]
        var accepted = allow
        accepted.insert("0")
        for attempt in 0..<2 {
            let r = sess.request("POST", Self.base + "/" + action + "/v1",
                                 form: pairs, headers: headers, cookieOverride: iosCookie)
            let c = code(of: r.json)
            if accepted.contains(c) { return r.json as? [String: Any] }
            if c == "1" && action != "luckyDraw" && attempt == 0 {
                log("[福利商城] 会话抖动，重建 iOS 会话重试")
                if !iosLogin() { return nil }
                continue
            }
            let msg: String = {
                if let d = r.json as? [String: Any] { return "\(d["msg"] ?? "")" }
                return String(r.body.prefix(120))
            }()
            log("[福利商城] \(action) 失败 code=\(c) \(msg)")
            return nil
        }
        return nil
    }

    private func drawCount(_ payload: [String: Any]) -> Int {
        guard let b = welfareAPI("findLotteryCount", payload, allow: []) else { return 0 }
        return Int("\(resdata(b, "findLotteryCount")["drawCount"] ?? "0")") ?? 0
    }

    private func queryResult(_ draw: [String: Any], _ label: String) -> Bool {
        for i in 0..<Self.maxQueries {
            if i > 0 { Thread.sleep(forTimeInterval: 1) }
            guard let b = welfareAPI("findWinInfo", draw, allow: ["1123"]) else { return false }
            let c = code(of: b)
            if c == "1123" {
                log("[\(label)] 抽奖结果-未中奖")
                return true
            }
            let data = resdata(b, "findWinInfo")
            let won = "\(data["isWin"] ?? "")".lowercased()
            if won == "true" || won == "1" {
                log("[\(label)] 中奖：\(data["prizeName"] ?? "请到活动页查看")")
                return true
            }
            if won != "false" && won != "0" { return false }
        }
        return false
    }

    // MARK: - 共用抽奖流程

    private func draw(_ label: String, _ activityId: String, _ source: String,
                      _ maxDraws: Int, _ maxCost: Int?, _ queryOnly: Bool) -> [String: Any] {
        if iosCookie.isEmpty, !iosLogin() {
            return ["ok": false, "msg": "\(label) iOS 会话登录失败"]
        }
        let payload = ["from": source, "acId": activityId]
        guard let activityBody = welfareAPI("findActivity", payload, allow: ["3"]) else {
            return ["ok": false, "msg": "\(label) 活动状态查询失败"]
        }
        let activity = resdata(activityBody, "findActivity")
        guard !activity.isEmpty else {
            return ["ok": false, "msg": "\(label) 活动状态查询失败"]
        }
        let c = code(of: activityBody)
        if c == "3" {
            let msg = "\(activityBody["msg"] ?? "活动已结束")"
            log("[\(label)] \(msg)")
            return ["ok": true, "msg": msg]
        }
        log("[\(label)] 活动状态 acState=\(activity["acState"] ?? "") 消耗积分=\(activity["consumptionIntegral"] ?? "免费")")
        guard "\(activity["acState"] ?? "")" == "2" else {
            return ["ok": true, "msg": "\(label) 活动未开放"]
        }
        let target = "\(activity["isTarget"] ?? "")".lowercased()
        guard target == "true" || target == "1" else {
            return ["ok": true, "msg": "\(label) 当前账号不满足参与条件"]
        }
        if let limit = maxCost {
            let raw = "\(activity["consumptionIntegral"] ?? "")"
            if raw.isEmpty {
                if "\(activity["luckType"] ?? "")" == "1" {
                    return ["ok": false, "msg": "\(label) 消耗配置缺失"]
                }
            } else {
                let cost = Int(raw) ?? 0
                if limit <= 0 || cost > limit {
                    return ["ok": false, "msg": "\(label) 单次消耗 \(raw) 积分超过上限 \(limit)"]
                }
            }
        }
        var count = drawCount(payload)
        if queryOnly {
            log("[\(label)] [查询模式] 剩余 \(count) 次")
            return ["ok": true, "msg": "剩余 \(count) 次"]
        }
        let budget = min(max(0, count), max(0, maxDraws))
        if budget <= 0 {
            log("[\(label)] 剩余 \(count) 次，本轮无需抽奖")
            return ["ok": true, "msg": "剩余 \(count) 次"]
        }
        var drawn = 0
        for attempt in 0..<budget {
            if attempt > 0 { Thread.sleep(forTimeInterval: Self.drawInterval) }
            var req = payload
            req["reqSeq"] = UCrypto.randomHex(32)
            req["imei"] = UCrypto.randomHex(32).uppercased()
            guard let submitted = welfareAPI("luckyDraw", req,
                                             allow: ["1123", "1124", "1126", "1129"]) else {
                return ["ok": drawn > 0, "msg": "\(label) 抽奖提交失败，已停止（不重发写请求）"]
            }
            let sc = code(of: submitted)
            if sc == "1124" || sc == "1126" {
                let msg = "\(submitted["msg"] ?? (sc == "1126" ? "积分不足" : "不满足参与条件"))"
                log("[\(label)] \(msg)")
                break
            }
            if sc == "1123" {
                log("[\(label)] 抽奖结果-未中奖")
            } else {
                if sc == "1129" { log("[\(label)] 繁忙，查询结果与次数确认") }
                Thread.sleep(forTimeInterval: Self.resultWait)
                _ = queryResult(req, label)
            }
            let remaining = drawCount(req)
            if remaining >= count {
                log("[\(label)] 次数未减少，停止继续提交")
                break
            }
            drawn += 1
            log("[\(label)] 第 \(drawn) 次完成，剩余次数 \(count)→\(remaining)")
            count = remaining
            if remaining == 0 { break }
        }
        return ["ok": drawn > 0, "msg": "\(label) 完成 \(drawn) 次，剩余 \(count) 次"]
    }

    // MARK: - 入口

    func nineGrid() -> [String: Any] {
        return draw("福利商城九宫格", "AC20260920094443", "ZXGS97000020362", 3, nil, false)
    }

    func slot() -> [String: Any] {
        return draw("福利商城好运开转", "AC20261111142835", "ZXGS97000020415", 3, 10, false)
    }
}
