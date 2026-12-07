//
//  Onekey.swift
//  UnicomSignApp — 联通登录态 / HAR 凭证提取 / 余量查询
//  接口来源：yule153604/cu-tools、xbwlgzs1/unicom-daily-tasks、chavyleung/scripts
//

import Foundation

struct UResponse {
    let status: Int
    let body: String
    let json: Any?
    let headers: [String: String]
}

final class UnicomSession {
    static let shared = UnicomSession()

    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1_2 like Mac OS X) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 " +
        "unicom{version:iphone_c@11.0503}"

    private var conf: [String: Any] = [:]
    var onLog: ((String) -> Void)?

    private init() { reload() }

    // MARK: - 状态
    private func str(_ key: String) -> String { conf[key] as? String ?? "" }

    var token: String { str("token_online") }
    var appId: String { str("appId") }
    var mobile: String { str("mobile") }
    var ecsToken: String { str("ecs_token") }
    var cookie: String { str("cookie") }
    var province: String { str("province") }
    var capturedAt: String { str("capturedAt") }
    var encryptMobile: String { str("encryptmobile") }
    var lotteryURL: String { str("lotteryUrl") }

    func hasCredential() -> Bool { !token.isEmpty }

    func reload() {
        conf = SeedService.merged(SeedService.loadBootstrap(), SeedService.loadVault())
    }

    func save(_ patch: [String: Any]) {
        conf = SeedService.merged(conf, patch)
        SeedService.saveVault(conf)
    }

    func clear() {
        conf = [:]
        SeedService.dropVault()
        log("[凭证] 已清空本机联通凭证")
    }

    func setCredential(token: String, appId: String, mobile: String, cookie: String) {
        save([
            "token_online": token,
            "appId": appId,
            "mobile": mobile,
            "cookie": cookie,
            "capturedAt": nowString(),
            "source": "manual-or-sms"
        ])
        log("[凭证] 已写入设备沙盒，手机号 \(mask(mobile))")
    }

    func status() -> [String: Any] {
        return [
            "has": hasCredential(),
            "mobile": mask(mobile),
            "province": province,
            "capturedAt": capturedAt,
            "source": str("source"),
            "hasEcs": !ecsToken.isEmpty
        ]
    }

    // MARK: - 日志
    func log(_ line: String) { onLog?(line) }

    private func mask(_ m: String) -> String {
        guard m.count == 11 else { return m.isEmpty ? "未识别" : m }
        let a = String(m.prefix(3)), b = String(m.suffix(4))
        return a + "****" + b
    }

    private func nowString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    // MARK: - HTTP
    @discardableResult
    func request(_ method: String,
                 _ url: String,
                 form: [String: String]? = nil,
                 json: [String: Any]? = nil,
                 headers: [String: String]? = nil,
                 cookieOverride: String? = nil,
                 follow: Bool = true) -> UResponse {
        guard let u = URL(string: url) else {
            return UResponse(status: 0, body: "URL 非法", json: nil, headers: [:])
        }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = 35
        req.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("keep-alive", forHTTPHeaderField: "Connection")

        let ck = cookieOverride ?? cookie
        if !ck.isEmpty { req.setValue(ck, forHTTPHeaderField: "Cookie") }

        if let h = headers {
            for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let f = form {
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let pairs = f.map { k, v in
                "\(k.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? k)=" +
                "\(v.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? v)"
            }
            req.httpBody = pairs.joined(separator: "&").data(using: .utf8)
        }
        if let j = json,
           let d = try? JSONSerialization.data(withJSONObject: j, options: []) {
            req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = d
        }

        let sem = DispatchSemaphore(value: 0)
        var result = UResponse(status: 0, body: "", json: nil, headers: [:])
        let task = URLSession.shared.dataTask(with: req) { data, rsp, err in
            var hs: [String: String] = [:]
            if let h = rsp as? HTTPURLResponse {
                for (k, v) in h.allHeaderFields { hs["\(k)"] = "\(v)" }
            }
            let body = data.flatMap { String(data: $0, encoding: .utf8) }
                ?? (err?.localizedDescription ?? "")
            var obj: Any? = nil
            if let d = data, let o = try? JSONSerialization.jsonObject(with: d) { obj = o }
            result = UResponse(
                status: (rsp as? HTTPURLResponse)?.statusCode ?? 0,
                body: body,
                json: obj,
                headers: hs
            )
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 45)
        return result
    }

    // MARK: - HAR 导入
    /// 从 HAR 请求/响应全文中提取 token_online、appId、手机号、ecs_token、Cookie、
    /// 抽奖 encryptmobile 与抽奖 URL；全部只写本机沙盒。
    @discardableResult
    func importHAR(_ text: String, name: String) -> [String] {
        var lines: [String] = ["[HAR] 解析 \(name)"]
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let logObj = obj["log"] as? [String: Any],
              let entries = logObj["entries"] as? [[String: Any]] else {
            lines.append("[HAR] 不是有效的 HAR 文件")
            lines.forEach { log($0) }
            return lines
        }

        var corpus = ""
        var bestCookie = ""
        var hit = 0
        for e in entries {
            guard let req = e["request"] as? [String: Any] else { continue }
            let url = req["url"] as? String ?? ""
            hit += 1

            if let pd = req["postData"] as? [String: Any] {
                if let t = pd["text"] as? String { corpus += " " + t }
                if let ps = pd["params"] as? [[String: Any]] {
                    for p in ps {
                        corpus += " \(p["name"] as? String ?? "")=\(p["value"] as? String ?? "")"
                    }
                }
            }
            if let hs = req["headers"] as? [[String: Any]] {
                for h in hs {
                    if ((h["name"] as? String) ?? "").lowercased() == "cookie",
                       let c = h["value"] as? String, c.count > bestCookie.count {
                        bestCookie = c
                    }
                }
            }
            if let rsp = e["response"] as? [String: Any],
               let content = rsp["content"] as? [String: Any],
               let t = content["text"] as? String {
                corpus += " " + t
            }
            corpus += " " + url

            if url.contains("doubleball/choujiang") || url.contains("dailylottery") {
                let em = UCrypto.firstMatch("encryptmobile=([^&\\s\"']+)", in: url)
                if !em.isEmpty {
                    save(["encryptmobile": em, "lotteryUrl": url])
                }
            }
        }

        let tok = UCrypto.firstMatch("token_online[\"=:]+([^\"&\\s,}]+)", in: corpus)
        let aid = UCrypto.firstMatch("appId[\"=:]+([^\"&\\s,}]+)", in: corpus)
        let num = UCrypto.firstMatch("desmobile[\"=:]+([0-9]{11})", in: corpus)
        let ecs = UCrypto.firstMatch("ecs_token[\"=:]+([^\"&\\s,;}]+)", in: corpus)

        if !tok.isEmpty {
            save([
                "token_online": tok,
                "appId": aid.isEmpty ? (appId.isEmpty ? UCrypto.appId() : appId) : aid,
                "mobile": num.isEmpty ? mobile : num,
                "cookie": bestCookie,
                "ecs_token": ecs,
                "capturedAt": nowString(),
                "source": "HAR 导入"
            ])
            lines.append("[HAR] 找到 token_online，手机号 \(mask(num.isEmpty ? mobile : num))")
        } else {
            lines.append("[HAR] 未找到 token_online：请确认抓包包含联通 App 登录或 onLine.htm 请求")
        }
        if !bestCookie.isEmpty { lines.append("[HAR] Cookie 已提取 \(bestCookie.count) 字符") }
        if !ecs.isEmpty { lines.append("[HAR] ecs_token 已提取") }
        lines.append("[HAR] 共扫描 \(hit) 条请求")
        lines.forEach { log($0) }
        return lines
    }

    // MARK: - 在线登录（token_online 换 ecs_token）
    @discardableResult
    func onlineLogin() -> Bool {
        guard !token.isEmpty else {
            log("[登录] 缺少 token_online，请先导入 HAR 或短信登录")
            return false
        }
        let aid = appId.isEmpty ? UCrypto.appId() : appId
        let form: [String: String] = [
            "token_online": token,
            "reqtime": nowString(),
            "appId": aid,
            "version": "iphone_c@11.0503",
            "step": "bindlist",
            "isFirstInstall": "0",
            "deviceModel": "iPhone14,6",
            "uniqueIdentifier": "ios" + UCrypto.randomHex(32)
        ]
        let r = request("POST",
                        "https://m.client.10010.com/mobileService/onLine.htm",
                        form: form)
        guard let d = r.json as? [String: Any], "\(d["code"] ?? "")" == "0" else {
            log("[登录] onLine.htm 失败 HTTP\(r.status) \(r.body.prefix(180))")
            return false
        }
        let m = "\(d["desmobile"] ?? "")"
        let ecs = "\(d["ecs_token"] ?? "")"
        var ck = cookie
        if !ecs.isEmpty && !ck.contains("ecs_token=") {
            ck += (ck.isEmpty ? "" : "; ") + "ecs_token=\(ecs)"
        }
        var province = ""
        if let list = d["list"] as? [[String: Any]], let first = list.first {
            province = "\(first["proName"] ?? "")"
        }
        save([
            "mobile": m.isEmpty ? mobile : m,
            "ecs_token": ecs,
            "cookie": ck,
            "appId": aid,
            "province": province
        ])
        log("[登录] 成功 \(mask(m.isEmpty ? mobile : m)) \(province)")
        return true
    }

    // MARK: - 余量查询
    func queryOverview() -> [String: Any] {
        if mobile.isEmpty || ecsToken.isEmpty { onlineLogin() }
        var m = mobile
        if m.isEmpty { m = UCrypto.firstMatch("desmobiel=([0-9]{11})", in: cookie) }
        guard !m.isEmpty else {
            return ["ok": false, "msg": "未识别手机号，请先登录或导入 HAR"]
        }
        let url = "https://m.client.10010.com/mobileService/home/queryUserInfoSeven.htm" +
            "?version=iphone_c@11.0503&desmobiel=\(m)&showType=3"
        let r = request("GET", url)
        guard let d = r.json as? [String: Any], "\(d["code"] ?? "")" == "Y",
              let data = d["data"] as? [String: Any],
              let list = data["dataList"] as? [[String: Any]] else {
            log("[一键查] 余量接口失败 HTTP\(r.status) \(r.body.prefix(180))")
            return ["ok": false, "msg": "余量接口返回异常 HTTP\(r.status)"]
        }
        var items: [[String: Any]] = []
        for it in list {
            items.append([
                "title": "\(it["remainTitle"] ?? "")",
                "number": "\(it["number"] ?? "")",
                "unit": "\(it["unit"] ?? "")"
            ])
        }
        log("[一键查] 余量读取成功，\(items.count) 项")
        return ["ok": true, "items": items, "mobile": mask(m)]
    }
}
