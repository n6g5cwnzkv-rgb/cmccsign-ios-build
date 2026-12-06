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

    init() {
        loadSeed()
    }

    func loadSeed() {
        guard let url = Bundle.main.url(forResource: "seed", withExtension: "json", subdirectory: "assets"),
              let raw = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return }
        seed = j
        okConf = j["onekey"] as? [String: Any]
        tpl = okConf?["template"] as? [String: Any]
    }

    func hasTemplate() -> Bool {
        guard let t = tpl else { return false }
        return !(t["xk"] as? String ?? "").isEmpty
    }

    func capturedAt() -> String { okConf?["capturedAt"] as? String ?? "内置种子" }

    func statusJSON() -> String {
        let d: [String: Any] = [
            "has": hasTemplate(), "capturedAt": capturedAt(),
            "source": okConf?["source"] as? String ?? "", "fromImport": false
        ]
        return (try? JSONSerialization.data(withJSONObject: d, options: [])).flatMap {
            String(data: $0, encoding: .utf8)
        } ?? "{\"has\":false}"
    }

    /// 从 seed.json 里的明文密钥构造 AES（与 Python 常量一致）
    private func aes(req: Bool) throws -> AES128CBC {
        let key = req ? (okConf?["reqKey"] as? String ?? "bAIgvwAuA4tbDr9d")
                      : (okConf?["respKey"] as? String ?? "GS7VelkJl5IT1uwQ")
        let iv = okConf?["iv"] as? String ?? "9791027341711819"
        return try AES128CBC(key: key, iv: iv)
    }

    private func tokAES() throws -> AES128CBC {
        return try AES128CBC(key: okConf?["tokKey"] as? String ?? "bAIgvwAuA4tbDr9d",
                             iv: okConf?["iv"] as? String ?? "9791027341711819")
    }

    /// 复现 CHINA MOBILE 私有签名头
    private func headers(url: String, plain: String, ts: String, nonce: String) throws -> [String: String] {
        guard let t = tpl, let xk = t["xk"] as? String else { throw CryptoError.invalidKey }
        let path = url.replacingOccurrences(of: "https://\(Self.host)", with: "")
        let salt = okConf?["salt"] as? String ?? "Leadeon/SecurityOrganization"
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
