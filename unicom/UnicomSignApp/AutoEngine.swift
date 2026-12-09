//
//  AutoEngine.swift
//  UnicomSignApp — 联通日常任务原生引擎
//  6 宫格签到 / 任务中心 / 月签有礼 / 话费红包 / 天天抽奖 / 余量查询
//

import Foundation

final class AutoEngine {
    private let sess = UnicomSession.shared
    private static let activity = "https://activity.10010.com/sixPalaceGridTurntableLottery"
    private var stopped = false

    func stop() { stopped = true }

    private func log(_ line: String) { sess.log(line) }

    private func brief(_ r: UResponse) -> String {
        if let d = r.json as? [String: Any] {
            let code = d["code"] ?? d["status"] ?? ""
            let desc = d["desc"] ?? d["msg"] ?? d["rsp_desc"] ?? ""
            return "HTTP\(r.status) code=\(code) \(desc)".trimmingCharacters(in: .whitespaces)
        }
        return "HTTP\(r.status) \(r.body.prefix(120))"
    }

    // MARK: - 调度
    func run(ids: [String]) -> [String: Any] {
        stopped = false
        var results: [[String: Any]] = []
        for id in ids {
            if stopped { break }
            var item: [String: Any]
            switch id {
            case "query": item = wrap("一键查余量", sess.queryOverview())
            case "sign": item = signIn()
            case "task": item = taskCenter()
            case "month": item = monthSign()
            case "red": item = redPacket()
            case "lottery": item = lottery()
            case "market": item = wrap("权益超市", MarketService().run())
            case "welfare": item = wrap("福利商城九宫格", WelfareService().nineGrid())
            case "slot": item = wrap("好运开转", WelfareService().slot())
            default: item = ["name": id, "ok": false, "msg": "未知任务"]
            }
            results.append(item)
        }
        return ["ok": true, "results": results]
    }

    private func wrap(_ name: String, _ r: [String: Any]) -> [String: Any] {
        var out = r
        out["name"] = name
        if out["ok"] == nil { out["ok"] = true }
        return out
    }

    private func result(_ name: String, _ ok: Bool, _ msg: String) -> [String: Any] {
        log("[\(name)] \(msg)")
        return ["name": name, "ok": ok, "msg": msg]
    }

    // MARK: - 6 宫格签到
    func signIn() -> [String: Any] {
        let imei = UUID().uuidString
        let check = sess.request(
            "GET",
            Self.activity + "/signin/getContinuous",
            headers: ["Referer": "https://img.client.10010.com/"],
            cookieOverride: nil
        )
        // imei 作为查询参数补进 URL（避免拼进 form 被丢弃）
        var items: [String: String] = [:]
        if let j = check.json as? [String: Any], "\(j["code"] ?? "")" == "0000" {
            if let d = j["data"] as? [String: Any],
               "\(d["todayIsSignIn"] ?? "n")" == "y" {
                return result("每日签到", true, "今日已签到")
            }
        } else {
            log("[每日签到] 状态查询：\(brief(check))")
        }
        items["imei"] = imei
        let sign = sess.request(
            "POST",
            Self.activity + "/signin/daySign",
            form: [:],
            headers: [
                "Referer": "https://img.client.10010.com/",
                "X-Requested-With": "XMLHttpRequest"
            ]
        )
        guard let j = sign.json as? [String: Any] else {
            return result("每日签到", false, brief(sign))
        }
        let code = "\(j["code"] ?? "")"
        if code == "0000" {
            let d = j["data"] as? [String: Any] ?? [:]
            return result("每日签到", true,
                          "签到成功 \(d["statusDesc"] ?? "") \(d["redSignMessage"] ?? "")")
        }
        if code == "0002" { return result("每日签到", true, "今日已完成签到") }
        return result("每日签到", false, "[\(code)] \(j["desc"] ?? "")")
    }

    // MARK: - 签到任务中心
    func taskCenter() -> [String: Any] {
        let header = ["Referer": "https://img.client.10010.com/"]
        var done = 0, claimed = 0
        for round in 0..<4 {
            if stopped { break }
            let r = sess.request("GET",
                                 Self.activity + "/task/taskList?type=2",
                                 headers: header)
            guard let j = r.json as? [String: Any], "\(j["code"] ?? "")" == "0000",
                  let data = j["data"] as? [String: Any] else {
                return result("任务中心", done > 0 || claimed > 0,
                              "任务列表读取失败：\(brief(r))")
            }
            var all = data["taskList"] as? [[String: Any]] ?? []
            if let tags = data["tagList"] as? [[String: Any]] {
                for t in tags {
                    if let sub = t["taskDTOList"] as? [[String: Any]] { all += sub }
                }
            }
            if all.isEmpty {
                if round == 0 { log("[任务中心] 当前无任务") }
                break
            }

            var acted = false
            for task in all {
                if stopped { break }
                let state = "\(task["taskState"] ?? "")"
                let type = "\(task["taskType"] ?? "")"
                let tid = "\(task["id"] ?? "")"
                let name = "\(task["taskName"] ?? "任务")"
                if tid.isEmpty || tid == "null" { continue }

                if state == "1" && type == "5" {
                    if let url = task["url"] as? String,
                       url.count > 4 && url.hasPrefix("http") {
                        _ = sess.request("GET", url, headers: header)
                    }
                    let orderId = UCrypto.randomAlnum(32).uppercased()
                    _ = sess.request("POST",
                                     "https://m.client.10010.com/taskcallback/topstories/gettaskip",
                                     form: ["mobile": sess.mobile, "orderId": orderId],
                                     headers: header)
                    let u = Self.activity +
                        "/task/completeTask?taskId=\(tid)&orderId=\(orderId)&systemCode=QDQD"
                    let rr = sess.request("GET", u, headers: header)
                    if let jj = rr.json as? [String: Any], "\(jj["code"] ?? "")" == "0000" {
                        done += 1
                        acted = true
                        log("[任务中心] 完成 \(name)")
                    } else {
                        log("[任务中心] \(name) 失败：\(brief(rr))")
                        if "\(rr.body)".contains("0329") { break }
                    }
                } else if state == "0" {
                    let u = Self.activity + "/task/getTaskReward?taskId=\(tid)"
                    let rr = sess.request("GET", u, headers: header)
                    if let jj = rr.json as? [String: Any], "\(jj["code"] ?? "")" == "0000" {
                        claimed += 1
                        acted = true
                        log("[任务中心] 领取 \(name)")
                    } else {
                        log("[任务中心] 领取 \(name) 失败：\(brief(rr))")
                    }
                }
            }
            if !acted { break }
        }
        return result("任务中心", done > 0 || claimed > 0,
                      "完成 \(done) 项，领取 \(claimed) 项")
    }

    // MARK: - 月签有礼
    func monthSign() -> [String: Any] {
        let header = ["Referer": "https://img.client.10010.com/"]
        let r = sess.request("GET",
                             Self.activity + "/floor/getMonthSign",
                             headers: header)
        guard let j = r.json as? [String: Any], "\(j["code"] ?? "")" == "0000",
              let data = j["data"] as? [String: Any],
              let list = data["taskList"] as? [[String: Any]] else {
            return result("月签有礼", false, brief(r))
        }
        var got = 0
        for t in list {
            if stopped { break }
            guard "\(t["taskStatus"] ?? "")" == "1",
                  let tid = t["taskId"] as? String, let rid = t["id"] as? String else { continue }
            let u = Self.activity +
                "/task/getTaskReward?taskId=\(tid)&taskType=30&id=\(rid)"
            let rr = sess.request("GET", u, headers: header)
            if let jj = rr.json as? [String: Any], "\(jj["code"] ?? "")" == "0000" {
                got += 1
            }
        }
        return result("月签有礼", got > 0, got > 0 ? "领取 \(got) 份月签奖励" : "暂无可领奖励")
    }

    // MARK: - 话费红包
    func redPacket() -> [String: Any] {
        let r = sess.request("POST",
                             "https://act.10010.com/SigninApp/convert/getTelephone",
                             form: [:],
                             headers: ["Origin": "https://img.client.10010.com"])
        guard let j = r.json as? [String: Any], "\(j["status"] ?? "")" == "0000",
              let d = j["data"] as? [String: Any] else {
            return result("话费红包", false, brief(r))
        }
        let amount = "\(d["telephone"] ?? "0")"
        let expire = "\(d["needexpNumber"] ?? "0")"
        return result("话费红包", true, "总额 \(amount) 元，其中 \(expire) 元即将到期")
    }

    // MARK: - 天天抽奖（HAR 抓到的 encryptmobile / 抽奖 URL 驱动）
    func lottery() -> [String: Any] {
        let em = sess.encryptMobile
        guard !em.isEmpty else {
            return result("天天抽奖", false, "缺少 encryptmobile：请先导入含抽奖页的 HAR")
        }
        let u = sess.lotteryURL.isEmpty
            ? "https://m.client.10010.com/dailylottery/static/doubleball/choujiang?usernumberofjsp=\(em)"
            : sess.lotteryURL
        var wins: [String] = []
        for _ in 0..<3 {
            if stopped { break }
            let r = sess.request("POST", u, headers: [
                "Referer": "https://m.client.10010.com/dailylottery/static/doubleball/firstpage?encryptmobile=\(em)"
            ])
            if let j = r.json as? [String: Any] {
                wins.append("\(j["RspMsg"] ?? j["msg"] ?? "已提交")")
            } else {
                wins.append(brief(r))
                break
            }
        }
        return result("天天抽奖", !wins.isEmpty, wins.joined(separator: " / "))
    }
}
