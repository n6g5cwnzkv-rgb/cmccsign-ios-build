//
//  SSOService.swift
//  CmccSignApp iOS — 长期凭证自动续期（对齐 Android _relogin_long_term）
//
//  抓一次含 /qwhdsso/appTokenLogin 的 HAR，提取 jwtToken + appSessionToken，
//  之后每次 GET qwhdsso/login 拿动态新 sid 换票，落地页下发新的 QWHD_SESSION_TOKEN，
//  不再需要反复抓包。
//

import Foundation

class SSOService {
    static let base = "https://wx.10086.cn"
    static let actUrl = base + "/qwhdhub/qwhdmark/1021122301"
        + "?lc_traceid=ykIX-PhHys&channelId=P00000057578&yx=9000348286"
        + "&redCode=rec_feedHotZoneApp_P00000057578"
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148/wkwebview"

    /// 长期凭证落盘（App 沙盒 Documents，不上传）
    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("sso.json")
    }

    var onLog: ((String) -> Void)?
    private var lastError = ""
    private func log(_ s: String) { onLog?(s) }

    // MARK: - 凭证读写

    private func load() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: Self.url.path),
              let raw = try? Data(contentsOf: Self.url),
              let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            // v2.15：首次启动用 CI 注入的引导凭证，点一次「一键登录」即可换票，免 HAR
            return BootstrapConfig.sso
        }
        return j
    }

    private func save(_ j: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]) else { return }
        try? d.write(to: Self.url, options: .atomic)
    }

    func hasCredential() -> Bool {
        guard let j = load() else { return false }
        let jwt = j["jwtToken"] as? String ?? ""
        let tok = j["appSessionToken"] as? String ?? ""
        return !jwt.isEmpty || !tok.isEmpty
    }

    /// AI豆苗 userLoginV2 需要的 ticket（appSessionToken 即完整 JSESSIONID 串）
    func ticket() -> String {
        guard let j = load() else { return "" }
        return j["appSessionToken"] as? String ?? ""
    }

    func statusJSON() -> String {
        let j = load() ?? [:]
        let jwt = j["jwtToken"] as? String ?? ""
        let tok = j["appSessionToken"] as? String ?? ""
        let d: [String: Any] = [
            "ok": hasCredential(),
            "hasJwt": !jwt.isEmpty,
            "hasToken": !tok.isEmpty,
            "capturedAt": j["capturedAt"] as? String ?? "",
            "renewedAt": j["renewedAt"] as? String ?? "",
            "text": hasCredential() ? "长期凭证已装载 · 可自动续期" : "未装载长期凭证",
            "lastError": lastError
        ]
        return (try? JSONSerialization.data(withJSONObject: d, options: []))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false}"
    }

    /// 手机号十六进制 userCheckId
    private static func userCheckId(_ phone: String) -> String {
        guard let n = Int(phone.trimmingCharacters(in: .whitespaces)), n > 0 else { return "" }
        return String(n, radix: 16)
    }

    // MARK: - 从 HAR 提取长期凭证

    /// 从 HAR 里找 /qwhdsso/appTokenLogin 或 jwtLogin 请求，提取完整 profile + jwt + token
    func extractFromHAR(_ text: String) -> (ok: Bool, summary: String) {
        var entries: [[String: Any]] = []
        if let d = text.data(using: .utf8),
           let doc = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            let lg = doc["log"] as? [String: Any] ?? doc
            entries = (lg["entries"] as? [[String: Any]]) ?? (doc["entries"] as? [[String: Any]]) ?? []
        }
        guard !entries.isEmpty else { return (false, "未识别到 HAR 条目") }

        for e in entries {
            let req = e["request"] as? [String: Any] ?? [:]
            let url = req["url"] as? String ?? ""
            guard url.contains("/qwhdsso/appTokenLogin") || url.contains("/qwhdsso/jwtLogin")
               || url.contains("/qwhdsso/loginPath") else { continue }
            guard let body = (req["postData"] as? [String: Any])?["text"] as? String,
                  let bd = body.data(using: .utf8),
                  let b = (try? JSONSerialization.jsonObject(with: bd)) as? [String: Any] else { continue }
            let jwt = b["jwtToken"] as? String ?? ""
            let token = b["token"] as? String ?? ""
            guard !jwt.isEmpty || !token.isEmpty else { continue }

            // 响应里的新 jwt 更长效，优先取
            var bestJwt = jwt
            if let rt = (e["response"] as? [String: Any])?["content"] as? [String: Any],
               let txt = rt["text"] as? String, let td = txt.data(using: .utf8),
               let rj = (try? JSONSerialization.jsonObject(with: td)) as? [String: Any],
               let data = rj["data"] as? [String: Any],
               let newJwt = data["jwt"] as? String, !newJwt.isEmpty {
                bestJwt = newJwt
            }

            let actUrl = Self.actUrl
            let conf: [String: Any] = [
                "jwtToken": bestJwt,
                "appSessionToken": token,
                "provinceCode": b["provinceCode"] as? String ?? "290",
                "cityCode": b["cityCode"] as? String ?? "0291",
                "userCheckId": b["userCheckId"] as? String ?? "",
                "carrierOperator": b["carrierOperator"] as? String ?? "002",
                "appVersionCode": b["appVersionCode"] as? String ?? "12.5.8",
                "actUrl": actUrl,
                "capturedAt": Self.nowString()
            ]
            save(conf)
            return (true, "长期凭证已提取（jwt \(bestJwt.isEmpty ? "无" : "有") · App会话 \(token.isEmpty ? "无" : "有")），之后可自动续期")
        }
        return (false, "该 HAR 未找到 SSO 登录请求。请抓包时打开「中国移动APP签到页」完成一次登录，确保包含 /qwhdsso/appTokenLogin")
    }

    // MARK: - 动态换票（免抓包）

    /// GET qwhdsso/login 拿动态 sid → appTokenLogin/jwtLogin 换票 → GET 落地页拿新 QWHD_SESSION_TOKEN
    /// 成功后回写 wxCookie，返回可更新 OnekeyService 的 cookie 字典
    func refresh() -> (ok: Bool, cookie: [String: String], summary: String) {
        guard let j = load() else { return (false, [:], "未装载长期凭证，请先导入含 SSO 登录请求的 HAR") }
        let jwt = j["jwtToken"] as? String ?? ""
        let appToken = j["appSessionToken"] as? String ?? ""
        guard !jwt.isEmpty || !appToken.isEmpty else { return (false, [:], "长期凭证为空") }

        log("  [续期] 动态换票（无需抓包）")

        // 1) GET 登录页拿新 sid / loginPath / jwtLoginPath
        let pageUrl = Self.base + "/qwhdsso/login?dlwmh=true&actUrl="
            + (j["actUrl"] as? String ?? Self.actUrl).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let (pageData, pageResp) = Self.rawGet(pageUrl, cookie: nil)
        guard let pageResp, (pageResp as? HTTPURLResponse)?.statusCode == 200 else {
            return (false, [:], "SSO 登录页请求失败")
        }
        let html = String(data: pageData, encoding: .utf8) ?? ""
        guard let loginPath = Self.match(html, pattern: "loginPath\\s*=\\s*['\"]([^'\"]+)") else {
            return (false, [:], "登录页未下发 loginPath")
        }
        let jwtPath = Self.match(html, pattern: "jwtLoginPath\\s*=\\s*['\"]([^'\"]+)")
        let sid = Self.match(loginPath, pattern: "sid=([^&\\s'\"]+)") ?? ""
        log("  [续期] 动态 sid \(Self.mask(sid))")

        // 2) 构造 profile
        var profile: [String: Any] = [
            "provinceCode": j["provinceCode"] as? String ?? "290",
            "cityCode": j["cityCode"] as? String ?? "0291",
            "userCheckId": j["userCheckId"] as? String ?? "",
            "carrierOperator": j["carrierOperator"] as? String ?? "002",
            "appVersionCode": j["appVersionCode"] as? String ?? "12.5.8",
            "took": 150
        ]
        let phone = (j["phone"] as? String ?? "")
        if (profile["userCheckId"] as? String ?? "").isEmpty && !phone.isEmpty {
            profile["userCheckId"] = Self.userCheckId(phone)
        }

        // 3) 换票：jwtLogin 优先，失败降级 appTokenLogin
        var exchangeData: [String: Any]?
        var used = ""
        if !jwt.isEmpty, let jp = jwtPath {
            var body = profile
            body["jwtToken"] = jwt
            if let (ok, d) = Self.exchange(jp, body: body, referer: pageUrl), ok {
                exchangeData = d; used = "jwtLogin"
            } else {
                log("  [续期] jwtLogin 失败，降级 appTokenLogin")
            }
        }
        if exchangeData == nil && !appToken.isEmpty {
            var body = profile
            body["jwtToken"] = jwt.isEmpty ? NSNull() : jwt
            body["token"] = appToken
            if let (ok, d) = Self.exchange(loginPath, body: body, referer: pageUrl), ok {
                exchangeData = d; used = "appTokenLogin"
            }
        }
        guard let ed = exchangeData else {
            lastError = "jwtLogin / appTokenLogin 均失败"
            return (false, [:], lastError)
        }
        log("  [续期] \(used) 换票成功")

        // 回写新 jwt（更长效）
        if let newJwt = ed["jwt"] as? String, !newJwt.isEmpty {
            var u = j; u["jwtToken"] = newJwt; u["renewedAt"] = Self.nowString(); save(u)
        }

        // 4) GET 落地页拿新 QWHD_SESSION_TOKEN
        guard let landing = ed["url"] as? String, !landing.isEmpty else {
            return (false, [:], "换票成功但未返回落地页")
        }
        var cookie: [String: String] = [:]
        if let router = Self.cookieValue(OnekeyAuth.currentCookie(), key: "qwhd_center_router") {
            cookie["qwhd_center_router"] = router
        }
        let (_, landingResp) = Self.rawGet(landing, cookie: cookie)
        var found: [String: String] = [:]
        if let http = landingResp as? HTTPURLResponse {
            // iOS 可能把多个 Set-Cookie 合并，按分号拆后取三段核心
            let fields = http.allHeaderFields
            var setCk = ""
            for (k, v) in fields where (k as? String ?? "").lowercased() == "set-cookie" {
                setCk += ", " + (v as? String ?? "")
            }
            for key in ["qwhd_center_router", "QWHD_SESSION_TOKEN", "yx"] {
                if let val = Self.cookieValue(setCk, key: key) { found[key] = val }
            }
        }
        guard !(found["QWHD_SESSION_TOKEN"] ?? "").isEmpty else {
            lastError = "落地页未下发 QWHD_SESSION_TOKEN"
            return (false, [:], lastError)
        }
        log("  [续期] 新 QWHD_SESSION_TOKEN 已生成")
        return (true, found, "自动续期成功（\(used)）")
    }

    // MARK: - HTTP 工具

    private static func rawGet(_ url: String, cookie: [String: String]?) -> (Data, URLResponse?) {
        guard let u = URL(string: url) else { return (Data(), nil) }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let c = cookie, !c.isEmpty {
            req.setValue(c.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        return (try? URLSession.shared.synchronousDataTask(with: req)) ?? (Data(), nil)
    }

    private static func exchange(_ path: String, body: [String: Any], referer: String) -> (Bool, [String: Any]?)? {
        let url = path.hasPrefix("http") ? path : base + "/qwhdsso" + (path.hasPrefix("/") ? path : "/" + path)
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue(base, forHTTPHeaderField: "Origin")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        let (data, _) = (try? URLSession.shared.synchronousDataTask(with: req)) ?? (Data(), nil)
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (false, nil) }
        guard j["code"] as? String == "SUCCESS" else { return (false, nil) }
        return (true, j["data"] as? [String: Any] ?? [:])
    }

    private static func match(_ s: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []),
              let m = re.firstMatch(in: s, options: [], range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    private static func cookieValue(_ text: String, key: String) -> String? {
        for part in text.components(separatedBy: ";") {
            let p = part.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            if p.hasPrefix(key + "=") { return String(p.dropFirst(key.count + 1)) }
        }
        return nil
    }

    private static func mask(_ s: String) -> String {
        guard s.count > 10 else { return s }
        return String(s.prefix(12)) + "…"
    }

    private static func nowString() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }
}

/// 供 SSOService 读取当前 wxCookie（避免循环依赖）
struct OnekeyAuth {
    static func currentCookie() -> String {
        // 由 Bridge 在初始化时注入
        return currentCookieBlock?() ?? ""
    }
    static var currentCookieBlock: (() -> String)?

    /// v2.21：一键查（clientaccess）专用 Cookie，含 UID；领券中心取 UID 用。
    static func onekeyCookie() -> String { onekeyCookieBlock?() ?? "" }
    static var onekeyCookieBlock: (() -> String)?
}
