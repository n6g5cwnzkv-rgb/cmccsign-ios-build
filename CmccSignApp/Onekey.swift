//
//  Onekey.swift
//  CmccSignApp iOS — 一键查三接口直连（clientaccess.10086.cn）
//  从 seed.json 的 onekey 段读取凭证模板，本地复算签名 + AES，URLSession 直连。
//

import Foundation

struct OnekeyData {
    var ok = false
    var balance: String?
    var month: String?
    var realFee: String?
    var point: String?
    var ft: String?
    var fu: String?
    var dt: String?
    var du: String?
    var ct: String?
    var cu: String?
    var packs = 0
    var updatedAt: Int = 0
    var phone: String?
    var source = "一键查接口 · 本地直连"
    var errors: [String] = []

    func json() -> String {
        let d: [String: Any] = [
            "ok": ok, "live": ok,
            "balance": balance ?? "", "month": month ?? "", "realFee": realFee ?? "",
            "point": point ?? "", "ft": ft ?? "", "fu": fu ?? "",
            "dt": dt ?? "", "du": du ?? "", "ct": ct ?? "", "cu": cu ?? "",
            "packs": packs, "refreshedAt": updatedAt, "phone": phone ?? "",
            "source": source, "errors": errors
        ]
        guard let raw = try? JSONSerialization.data(withJSONObject: d, options: []),
              let s = String(data: raw, encoding: .utf8) else { return "{}" }
        return s
    }
}

class OnekeyService {
    static let host = "clientaccess.10086.cn"
    static let pFee = "/biz-orange/BN/realFeeQuery/getRealFee"
    static let pQry = "/biz-orange/BH/newPlanRemainQry/getNewPlanRemainQry"
    static let pScore = "/biz-orange/BN/scoreQueryService/getScoreQuery"

    private var seed: [String: Any]?
    private var okConf: [String: Any]?
    private var tpl: [String: Any]?
    private var fromImport = false

    /// 用户导入的凭证落盘位置（App 沙盒 Documents，不上传）
    static var importURL: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return d.appendingPathComponent("onekey.json")
    }

    init() {
        loadSeed()
    }

    func loadSeed() {
        // 优先用户导入的 onekey.json，其次内置 seed.json
        let imported = Self.importURL
        let useImported = FileManager.default.fileExists(atPath: imported.path)
        let url: URL? = useImported ? imported
            : Bundle.main.url(forResource: "seed", withExtension: "json", subdirectory: "assets")
        guard let u = url,
              let raw = try? Data(contentsOf: u),
              let j = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return }
        seed = j
        let conf = j["onekey"] as? [String: Any] ?? j
        okConf = conf
        tpl = conf["template"] as? [String: Any]
        // 只有有效模板才算就绪（脱敏模板 xk 为空 → 视为未配置）
        fromImport = useImported && hasTemplate()
    }

    func reload() { loadSeed() }

    /// 直接载入 onekey.json / seed.json 文本
    func importJSON(_ text: String) -> Bool {
        guard let d = text.data(using: .utf8),
              var j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
        let conf = j["onekey"] as? [String: Any] ?? j
        guard let t = conf["template"] as? [String: Any], !(t["xk"] as? String ?? "").isEmpty else {
            return false
        }
        // 统一存成 onekey.json 格式（顶层即 onekey 配置）
        if j["onekey"] == nil { j = conf }
        guard let out = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]) else { return false }
        try? out.write(to: Self.importURL, options: .atomic)
        loadSeed()
        return hasTemplate()
    }

    /// 从 HAR 解出一键查密文请求里的 template + cookie 并落盘
    func importHAR(_ text: String) -> (ok: Bool, summary: String) {
        var entries: [[String: Any]] = []
        if let d = text.data(using: .utf8),
           let doc = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            let log = doc["log"] as? [String: Any] ?? doc
            entries = (log["entries"] as? [[String: Any]]) ?? (doc["entries"] as? [[String: Any]]) ?? []
        }
        guard !entries.isEmpty else { return (false, "未识别到 HAR 请求条目（请导入 SSL 解密后的 HAR）") }
        let paths = [Self.pFee, Self.pQry, Self.pScore]
        /* v2.11：AES 常量是公开算法参数（Android 版亦硬编码），必须内建，
           不能依赖 seed.json —— 仓库脱敏版把 iv 清空，旧代码据此构造 AES 直接失败。 */
        let reqKey = "bAIgvwAuA4tbDr9d"
        let respKey = "GS7VelkJl5IT1uwQ"
        let tokKey = reqKey
        let iv = "9791027341711819"
        let salt = "Leadeon/SecurityOrganization"
        guard let aes = try? AES128CBC(key: reqKey, iv: iv) else { return (false, "密钥格式异常") }
        for e in entries {
            let req = e["request"] as? [String: Any] ?? [:]
            let url = req["url"] as? String ?? ""
            guard url.contains(Self.host), paths.contains(where: { url.contains($0) }) else { continue }
            guard let body = ((req["postData"] as? [String: Any])?["text"] as? String), !body.isEmpty,
                  let cipher = Data(base64Encoded: body) else { continue }
            guard let plain = try? aes.decrypt(cipher),
                  let tpl = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any],
                  !(tpl["xk"] as? String ?? "").isEmpty else { continue }
            // 提取 cookie
            var cookie = ""
            if let hs = req["headers"] as? [[String: Any]] {
                for h in hs where (h["name"] as? String ?? "").lowercased() == "cookie" {
                    cookie = h["value"] as? String ?? ""
                }
            }
            let clean = Self.cleanCookieStatic(cookie)
            var ua = ""
            if let hs = req["headers"] as? [[String: Any]] {
                for h in hs where (h["name"] as? String ?? "").lowercased() == "user-agent" {
                    ua = h["value"] as? String ?? ""
                }
            }
            let conf: [String: Any] = [
                "capturedAt": Self.nowString(),
                "source": "HAR 导入（iOS 自动解出 template）",
                "host": Self.host,
                "cookie": clean,
                "ua": ua.isEmpty ? "ChinaMobile/12.5.8 (iPhone; iOS 27.3; Scale/3.00)" : ua,
                "xqen": "2",
                "reqKey": reqKey,
                "respKey": respKey,
                "tokKey": tokKey,
                "iv": iv,
                "salt": salt,
                "template": tpl
            ]
            guard let out = try? JSONSerialization.data(withJSONObject: conf, options: [.prettyPrinted]) else { break }
            try? out.write(to: Self.importURL, options: .atomic)
            loadSeed()
            let tel = tpl["tel"] as? String ?? ""
            let masked = tel.count >= 7 ? String(tel.prefix(3)) + "****" + String(tel.suffix(4)) : tel
            return (true, "凭证已更新：\(masked) · Cookie \(clean.split(separator: ";").count) 段")
        }
        return (false, "该 HAR 中未找到含 SSL 解密请求体的一键查密文请求")
    }

    private static func cleanCookieStatic(_ c: String) -> String {
        let keep = ["qwhd_center_router", "QWHD_SESSION_TOKEN", "yx",
                    "jsessionid-cmcc", "grayscale", "JSESSIONID", "UID",
                    "Comment", "ticketID"]
        let parts = c.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { keep.contains($0.components(separatedBy: "=").first ?? "") }
        return parts.joined(separator: "; ")
    }

    private static func nowString() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }

    func hasTemplate() -> Bool {
        guard let t = tpl else { return false }
        return !(t["xk"] as? String ?? "").isEmpty
    }

    func capturedAt() -> String { okConf?["capturedAt"] as? String ?? "内置种子" }

    /// 供原生自动化引擎使用的登录态（来自 HAR 导入或内置 seed）
    func authCookie() -> String { okConf?["cookie"] as? String ?? "" }
    func authUA() -> String? { okConf?["ua"] as? String }

    func statusJSON() -> String {
        let d: [String: Any] = [
            "has": hasTemplate(), "capturedAt": capturedAt(),
            "source": okConf?["source"] as? String ?? "", "fromImport": fromImport
        ]
        return (try? JSONSerialization.data(withJSONObject: d, options: [])).flatMap {
            String(data: $0, encoding: .utf8)
        } ?? "{\"has\":false}"
    }

    /* v2.11：AES 常量内建（与 Android Python 版一致），不依赖可能被脱敏清空的 seed 字段 */
    private static let reqKey = "bAIgvwAuA4tbDr9d"
    private static let respKey = "GS7VelkJl5IT1uwQ"
    private static let tokKey = "bAIgvwAuA4tbDr9d"
    private static let iv = "9791027341711819"
    private static let salt = "Leadeon/SecurityOrganization"

    func aes(req: Bool) throws -> AES128CBC {
        let key = req ? Self.reqKey : Self.respKey
        return try AES128CBC(key: key, iv: Self.iv)
    }

    private func tokAES() throws -> AES128CBC {
        return try AES128CBC(key: Self.tokKey, iv: Self.iv)
    }

    /// 复现 CHINA MOBILE 私有签名头
    private func headers(url: String, plain: String, ts: String, nonce: String) throws -> [String: String] {
        guard let t = tpl, let xk = t["xk"] as? String else { throw CryptoError.invalidKey }
        let path = url.replacingOccurrences(of: "https://\(Self.host)", with: "")
        let salt = Self.salt
        let tokenData = try tokAES().encrypt("\(xk)_\(path)_\(ts)_\(nonce)".data(using: .utf8)!)
        let token = tokenData.base64EncodedString()
        let xs = md5Hex("\(url)_\(plain)_\(salt)")
        let jsid = jsidFromCookie()
        let sign = md5Hex("\(token)_\(ts)_\(nonce)_\(jsid)")
        let ua = okConf?["ua"] as? String ?? "ChinaMobile/12.5.8 (iPhone; iOS 27.3; Scale/3.00)"
        let xqen = okConf?["xqen"] as? String ?? "2"
        let cleanCookie = cleanCookie(okConf?["cookie"] as? String ?? "")
        return [
            "x-qen": xqen, "Accept": "*/*", "xs": xs, "x-sign": sign,
            "x-nonce": nonce, "x-token": token, "Accept-Encoding": "deflate",
            "Content-Type": "application/Json", "x-time": ts,
            "User-Agent": ua, "Cookie": cleanCookie
        ]
    }

    private func jsidFromCookie() -> String {
        let c = okConf?["cookie"] as? String ?? ""
        for seg in c.components(separatedBy: ";") {
            let p = seg.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("JSESSIONID=") { return String(p.dropFirst("JSESSIONID=".count)) }
        }
        return ""
    }

    private func cleanCookie(_ c: String) -> String {
        let keep = ["qwhd_center_router", "QWHD_SESSION_TOKEN", "yx",
                    "jsessionid-cmcc", "grayscale", "JSESSIONID", "UID",
                    "Comment", "ticketID"]
        let parts = c.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { keep.contains($0.components(separatedBy: "=").first ?? "") }
        return parts.joined(separator: "; ")
    }

    private func call(path: String) throws -> [String: Any] {
        guard let t = tpl else { throw CryptoError.invalidKey }
        let plainData = try JSONSerialization.data(withJSONObject: t, options: [])
        guard let plain = String(data: plainData, encoding: .utf8) else { throw CryptoError.invalidKey }
        let url = "https://\(Self.host)\(path)"
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        let nonce = String(Int.random(in: 10_000_000...99_999_999))
        let h = try headers(url: url, plain: plain, ts: ts, nonce: nonce)
        let body = try aes(req: true).encrypt(plainData).base64EncodedString()
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.httpBody = body.data(using: .utf8)
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }

        let (data, resp) = try URLSession.shared.synchronousDataTask(with: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "onekey", code: -1, userInfo: [NSLocalizedDescriptionKey: "HTTP 错误"])
        }
        // 响应是 base64(AES_CBC) 或原始 AES
        var cipher: Data? = Data(base64Encoded: data)
        if cipher == nil || cipher!.count % 16 != 0 { cipher = data }
        guard let c = cipher else { throw CryptoError.cryptoFailed }
        let dec = try aes(req: false).decrypt(c)
        guard let obj = try? JSONSerialization.jsonObject(with: dec) as? [String: Any] else {
            throw CryptoError.cryptoFailed
        }
        return obj
    }

    private func rspBody(_ o: [String: Any]) -> [String: Any] {
        return o["rspBody"] as? [String: Any] ?? [:]
    }

    private func num(_ v: Any?) -> Double {
        if let s = v as? String { return Double(s) ?? 0 }
        if let n = v as? NSNumber { return n.doubleValue }
        return 0
    }

    private func fmt(_ d: Double) -> String {
        return String(format: "%.2f", d)
    }

    func fetch() -> OnekeyData {
        var out = OnekeyData()
        guard hasTemplate() else {
            out.errors.append("未找到一键查凭证模板")
            return out
        }
        do {
            // 话费
            let fee = rspBody(try call(path: Self.pFee))
            out.balance = fee["realBalanceFee"] as? String
            out.month = fee["curFeeTotal"] as? String
            out.realFee = fee["realFee"] as? String
            // 余量
            let qry = rspBody(try call(path: Self.pQry))
            if let res = qry["newPlanRemainQryRes"] as? [String: Any] {
                if let flows = res["planRemianFlowListRes"] as? [[String: Any]] {
                    for group in flows {
                        let type = num(group["flowtype"])
                        let total = num(group["flowSumNum"])
                        let used = num(group["flowUsdNum"])
                        let unit = group["unit"] as? String ?? "03"
                        let div = unit == "03" ? 1024.0 : 1.0
                        if type == 0 {
                            out.ft = fmt(total / div); out.fu = fmt(used / div)
                        } else if type == 1 {
                            out.dt = fmt(total / div); out.du = fmt(used / div)
                        }
                    }
                }
                if let voices = res["planRemianVoiceListRes"] as? [[String: Any]] {
                    for g in voices {
                        out.ct = fmt(num(g["voiceSumNum"]))
                        out.cu = fmt(num(g["voiceUsdNum"]))
                    }
                }
            }
            out.packs = (qry["packNum"] as? Int) ?? 0
            // 积分
            let score = rspBody(try call(path: Self.pScore))
            out.point = score["pointValue"] as? String
            out.phone = tpl?["tel"] as? String
            out.updatedAt = Int(Date().timeIntervalSince1970 * 1000)
            out.ok = true
        } catch {
            out.errors.append(error.localizedDescription)
        }
        return out
    }
}

extension URLSession {
    /// iOS 上同步请求（在后台线程调用，勿阻塞主线程）
    func synchronousDataTask(with request: URLRequest) throws -> (Data, URLResponse) {
        var data: Data?
        var response: URLResponse?
        var error: Error?
        let sem = DispatchSemaphore(value: 0)
        let task = self.dataTask(with: request) { d, r, e in
            data = d; response = r; error = e; sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 25)
        if let e = error { throw e }
        guard let d = data, let r = response else { throw CryptoError.cryptoFailed }
        return (d, r)
    }
}
