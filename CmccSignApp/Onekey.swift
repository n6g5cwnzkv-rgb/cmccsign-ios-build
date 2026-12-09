//
//  Onekey.swift
//  CmccSignApp iOS — 一键查三接口直连（clientaccess.10086.cn）
//  从 seed.json 的 onekey 段读取凭证模板，本地复算签名 + AES，URLSession 直连。
//

import Foundation

/* v2.15：一键登录引导凭证。
   CI 从加密 secret 写入 assets/bootstrap.json，仓库里只放 {} 占位，不落真实票据。 */
struct BootstrapConfig {
    static func load() -> [String: Any]? {
        guard let u = Bundle.main.url(forResource: "bootstrap", withExtension: "json", subdirectory: "assets"),
              let raw = try? Data(contentsOf: u),
              let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        return j
    }
    static var onekey: [String: Any]? { load()?["onekey"] as? [String: Any] }
    static var sso: [String: Any]? { load()?["sso"] as? [String: Any] }
    /* v2.22：CI secret 把 autoLogin 写在 bootstrap 顶层，不在 onekey 里面。
       v2.21 只从 onekey 里找，导致 refreshSession 永远拿不到信封，410000 后必失败。 */
    static var autoLogin: [String: Any]? { load()?["autoLogin"] as? [String: Any] }
}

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
    var planNames: [String] = []
    var usedTotal: String?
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
            "packs": packs, "planNames": planNames, "usedTotal": usedTotal ?? "",
            "feeTotal": month ?? "", "refreshedAt": updatedAt, "phone": phone ?? "",
            "source": source, "errors": errors
        ]
        guard let raw = try? JSONSerialization.data(withJSONObject: d, options: []),
              let s = String(data: raw, encoding: .utf8) else { return "{}" }
        return s
    }
}

class OnekeyService {
    static let host = "clientaccess.10086.cn"
    /* v2.18：HAR 实证 getRealFee 路径不存在，真实余额接口是 getPayFeesQueryInfo（rspBody.balance） */
    static let pFee = "/biz-orange/BN/payFeesQuery/getPayFeesQueryInfo"
    static let pQry = "/biz-orange/BH/newPlanRemainQry/getNewPlanRemainQry"
    static let pScore = "/biz-orange/BN/scoreQueryService/getScoreQuery"
    static let pBill = "/biz-orange/BH/newBillsQry/getNewBills"
    static let pPlan = "/biz-orange/BN/userPlanQry/getUserPlanQryNew"
    /* v2.20：2026-12-07 13:53 HAR 实证，余额亦可从 getAccoutInfo 读取（微信/中国移动 App 现用接口） */
    static let pAcc = "/biz-orange/BH/accoutQry/getAccoutInfo"

    private var seed: [String: Any]?
    private var okConf: [String: Any]?
    private var tpl: [String: Any]?
    private var fromImport = false
    /* v2.13：自动化引擎走 wx.10086.cn 登录态，与一键查(clientaccess) cookie 是两套域名，
       必须分开存。wxCookie 只从 HAR 里 wx 签到接口(qwhdhub api mark)请求提取。 */
    private var wxCookie = ""
    private var wxUA = ""
    /* v2.19：一键查 JSESSIONID 过期（retCode 410000）时，用 autoLogin 信封现签新会话。
       信封由 CI 引导凭证注入，明文原样保存——网关签名 xs 会对它做哈希。 */
    private var autoLoginPlain = ""
    private var autoLoginURL = "https://client.app.coc.10086.cn/biz-orange/LN/uamrandcodelogin/autoLogin"
    /* v2.22：现签失败后 60 秒内不再重试。首页一次拉 5~6 个接口，
       旧版每个接口撞 410000 都现签一次，直接把账号打到 233031/214100 风控。 */
    private var refreshCooldownUntil: TimeInterval = 0
    /* v2.24：公开项目风控实测——214100 静默 2h / 214103 静默 24h（需人脸解封）。
       落盘到沙盒，重启后仍静默，避免高频 autoLogin 把手机 App 一起封掉。 */
    private static let riskStateURL: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return d.appendingPathComponent("cmcc_risk_state.json")
    }()
    private static let riskSilence: [String: TimeInterval] = [
        "214100": 2 * 3600, "214103": 24 * 3600
    ]
    private func riskBlockRemaining() -> (code: String, seconds: Int)? {
        guard let raw = try? Data(contentsOf: Self.riskStateURL),
              let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              let until = j["until"] as? Double, Date().timeIntervalSince1970 < until else { return nil }
        return (String(describing: j["code"] ?? ""), Int(until - Date().timeIntervalSince1970))
    }
    private func markRisk(_ code: String) {
        guard let dur = Self.riskSilence[code] else { return }
        let j: [String: Any] = ["code": code,
                                "until": Date().timeIntervalSince1970 + dur,
                                "at": Self.nowString()]
        try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted])
            .write(to: Self.riskStateURL, options: .atomic)
    }

    /// v2.25：随包携带的最新 wx 签到会话（来自当日 HAR），只在比沙盒导入更新时覆盖。
    static func bundledWxSession() -> [String: Any]? {
        guard let u = Bundle.main.url(forResource: "wxsession", withExtension: "json", subdirectory: "assets"),
              let raw = try? Data(contentsOf: u),
              let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        return j
    }

    /// v2.25：灵犀超级加倍令牌（HAR 若带 lingxi_sign_token 才会写入）
    private var lingxiToken = ""
    var wxLingxiToken: String { lingxiToken }

    /// 用户导入的凭证落盘位置（App 沙盒 Documents，不上传）
    static var importURL: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return d.appendingPathComponent("onekey.json")
    }

    init() {
        loadSeed()
    }

    func loadSeed() {
        // v2.17 关键修复：历史版本(v2.9~v2.14)用户手动导入的 onekey.json 会残留在沙盒，
        // 旧模板/cookie 早已失效却一直被优先读取，导致首页数据始终为空。
        // 现在只要 CI 注入的引导凭证有效，就优先用它；只有 wxCookie 继承沙盒里
        // 被 SSO 换票刷新过的最新值，保证一键查与登录态都 fresh。
        let bundledWX = Self.bundledWxSession()
        let bundledStamp = bundledWX?["capturedAt"] as? String ?? ""
        let imported = Self.importURL
        var importedConf: [String: Any]? = nil
        if FileManager.default.fileExists(atPath: imported.path),
           let raw = try? Data(contentsOf: imported),
           let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            importedConf = j["onekey"] as? [String: Any] ?? j
        }
        let importedStamp = importedConf?["capturedAt"] as? String ?? ""
        let preferBundled = (bundledWX?["wxCookie"] as? String ?? "").contains("QWHD_SESSION_TOKEN=")
            && (importedStamp.isEmpty || importedStamp < bundledStamp)
        lingxiToken = (bundledWX?["lingxiToken"] as? String ?? "").isEmpty
            ? (importedConf?["lingxiToken"] as? String ?? "")
            : (bundledWX?["lingxiToken"] as? String ?? "")
        if let boot = BootstrapConfig.onekey,
           let bt = boot["template"] as? [String: Any], !(bt["xk"] as? String ?? "").isEmpty {
            var bootConf = boot
            seed = bootConf
            okConf = bootConf
            tpl = bt
            // wxCookie 优先用沙盒里 SSO 换票后写回的最新值
            wxCookie = (importedConf?["wxCookie"] as? String ?? boot["wxCookie"] as? String ?? "")
            wxUA = (importedConf?["wxUA"] as? String ?? boot["wxUA"] as? String ?? "")
            if preferBundled, let bc = bundledWX?["wxCookie"] as? String {
                wxCookie = bc
                if let bu = bundledWX?["wxUA"] as? String, !bu.isEmpty { wxUA = bu }
            }

            /* v2.22：信封在 bootstrap 顶层，v2.21 只找 onekey.autoLogin → 必丢。 */
            applyAutoLogin(BootstrapConfig.autoLogin ?? (boot["autoLogin"] as? [String: Any]))
            /* v2.22：续期成功写回的 cookie 要比抓包模板优先，否则重启后又拿旧 JSESSIONID 撞 410000。 */
            if let fresh = importedConf?["cookie"] as? String,
               fresh.contains("JSESSIONID="),
               (importedConf?["ticketSource"] as? String ?? "") == "autoLogin" {
                okConf?["cookie"] = fresh
            }
            fromImport = false
            return
        }
        // 无有效引导凭证：回退用户导入文件 / 内置 seed.json
        if let conf = importedConf {
            seed = conf
            okConf = conf
            tpl = conf["template"] as? [String: Any]
            wxCookie = conf["wxCookie"] as? String ?? ""
            wxUA = conf["wxUA"] as? String ?? ""
            if preferBundled, let bc = bundledWX?["wxCookie"] as? String {
                wxCookie = bc
                if let bu = bundledWX?["wxUA"] as? String, !bu.isEmpty { wxUA = bu }
            }

            applyAutoLogin(conf["autoLogin"] as? [String: Any])
            fromImport = hasTemplate()
            return
        }
        guard let u = Bundle.main.url(forResource: "seed", withExtension: "json", subdirectory: "assets"),
              let raw = try? Data(contentsOf: u),
              let j = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return }
        seed = j
        let conf = j["onekey"] as? [String: Any] ?? j
        okConf = conf
        tpl = conf["template"] as? [String: Any]
        wxCookie = conf["wxCookie"] as? String ?? ""
        wxUA = conf["wxUA"] as? String ?? ""
            if preferBundled, let bc = bundledWX?["wxCookie"] as? String {
                wxCookie = bc
                if let bu = bundledWX?["wxUA"] as? String, !bu.isEmpty { wxUA = bu }
            }

        // 内置 seed.json 是脱敏占位（xk 为空），不算用户导入
        fromImport = false
    }

    private func applyAutoLogin(_ conf: [String: Any]?) {
        guard let c = conf else { return }
        if let p = c["plain"] as? String, !p.isEmpty { autoLoginPlain = p }
        if let u = c["url"] as? String, !u.isEmpty { autoLoginURL = u }
    }

    func reload() { loadSeed() }

    /// SSO 换票后更新 wxCookie（合并旧字段，保留新下发的核心票据）
    func setWxCookie(_ new: [String: String]) {
        var c = wxCookie
        for (k, v) in new { OnekeyService.setCookieValue(&c, key: k, value: v) }
        wxCookie = c
        // 同步落盘，避免重启丢登录态。引导凭证首次也要落完整模板，
        // 否则下次启动会把 onekey.json 当导入文件读、却找不到 template。
        var j: [String: Any] = okConf ?? [:]
        if let raw = try? Data(contentsOf: Self.importURL),
           let old = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            for (k, v) in old { j[k] = v }
        }
        j["wxCookie"] = wxCookie
        j["capturedAt"] = Self.nowString()
        if let out = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]) {
            try? out.write(to: Self.importURL, options: .atomic)
        }
    }

    static func setCookieValue(_ cookie: inout String, key: String, value: String) {
        let parts = cookie.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        var out = parts.filter { !$0.hasPrefix(key + "=") }
        out.insert("\(key)=\(value)", at: 0)
        cookie = out.joined(separator: "; ")
    }

    /// 从 Set-Cookie / Cookie 串里取指定键值（v2.19 autoLogin 现签会话用）
    static func cookieValue(_ cookie: String, key: String) -> String? {
        for seg in cookie.components(separatedBy: ";") {
            let p = seg.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix(key + "=") {
                let v = String(p.dropFirst(key.count + 1))
                    .components(separatedBy: ",").first ?? ""
                if !v.isEmpty { return v }
            }
        }
        return nil
    }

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

    /// 从 HAR 双域提取：
    ///  ① clientaccess.10086.cn 密文请求 → 解出一键查 template（签名用）
    ///  ② wx.10086.cn /qwhdhub/api/mark/* 请求 → 提取自动化引擎登录 Cookie
    /// 两套凭证域名不同，缺一不影响另一套落盘。
    func importHAR(_ text: String) -> (ok: Bool, summary: String) {
        var entries: [[String: Any]] = []
        if let d = text.data(using: .utf8),
           let doc = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            let log = doc["log"] as? [String: Any] ?? doc
            entries = (log["entries"] as? [[String: Any]]) ?? (doc["entries"] as? [[String: Any]]) ?? []
        }
        guard !entries.isEmpty else { return (false, "未识别到 HAR 请求条目（请导入 SSL 解密后的 HAR）") }

        /* v2.20：新 HAR 只抓到 getAccoutInfo/getNewBills，旧版只认 payFees/score 会导入失败 */
        let paths = [Self.pFee, Self.pQry, Self.pScore, Self.pBill, Self.pAcc]
        /* AES 常量是公开算法参数（Android 版亦硬编码），必须内建，
           不能依赖 seed.json —— 仓库脱敏版把 iv 清空，旧代码据此构造 AES 直接失败。 */
        let reqKey = "bAIgvwAuA4tbDr9d"
        let respKey = "GS7VelkJl5IT1uwQ"
        let tokKey = reqKey
        let iv = "9791027341711819"
        let salt = "Leadeon/SecurityOrganization"
        guard let aes = try? AES128CBC(key: reqKey, iv: iv) else { return (false, "密钥格式异常") }

        // ② 先扫 wx.10086.cn 登录 Cookie（自动化引擎用）
        var foundWxCookie = ""
        var foundWxUA = ""
        for e in entries {
            let req = e["request"] as? [String: Any] ?? [:]
            let url = req["url"] as? String ?? ""
            guard url.contains("wx.10086.cn"), url.contains("/qwhdhub/api/mark/") else { continue }
            guard let hs = req["headers"] as? [[String: Any]] else { continue }
            for h in hs {
                let n = (h["name"] as? String ?? "").lowercased()
                let v = h["value"] as? String ?? ""
                if n == "cookie" {
                    let c = Self.cleanWxCookie(v)
                    // 必须含三核心字段才算有效登录态
                    if c.contains("qwhd_center_router") && c.contains("QWHD_SESSION_TOKEN") && c.contains("yx") {
                        foundWxCookie = c
                    }
                } else if n == "user-agent" {
                    foundWxUA = v
                }
            }
            if !foundWxCookie.isEmpty { break }
        }

        /* v2.21：扫 autoLogin 密文信封（client.app.coc.10086.cn，独立 AES 密钥）
           用于会话 410000 时真机现签。必须保存它自己的明文模板，不能复用 login 的。 */
        var foundAutoLoginPlain = ""
        var foundAutoLoginURL = ""
        if let lnAES = try? AES128CBC(key: Self.lnReqKey, iv: Self.lnIV) {
            for e in entries {
                let req = e["request"] as? [String: Any] ?? [:]
                let url = req["url"] as? String ?? ""
                guard url.contains("client.app.coc.10086.cn"), url.contains("/autoLogin") else { continue }
                guard let body = ((req["postData"] as? [String: Any])?["text"] as? String), !body.isEmpty,
                      let cipher = Data(base64Encoded: body),
                      let plain = try? lnAES.decrypt(cipher),
                      let t = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any],
                      !(t["xk"] as? String ?? "").isEmpty else { continue }
                foundAutoLoginPlain = String(data: plain, encoding: .utf8) ?? ""
                foundAutoLoginURL = "https://client.app.coc.10086.cn/biz-orange/LN/uamonekeylogin/autoLogin"
                break
            }
        }

        // ① 再扫 clientaccess 密文 → template
        var foundTpl: [String: Any]?
        var onekeyCookie = ""
        var onekeyUA = ""
        for e in entries {
            let req = e["request"] as? [String: Any] ?? [:]
            let url = req["url"] as? String ?? ""
            guard url.contains(Self.host), paths.contains(where: { url.contains($0) }) else { continue }
            guard let body = ((req["postData"] as? [String: Any])?["text"] as? String), !body.isEmpty,
                  let cipher = Data(base64Encoded: body) else { continue }
            guard let plain = try? aes.decrypt(cipher),
                  let t = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any],
                  !(t["xk"] as? String ?? "").isEmpty else { continue }
            foundTpl = t
            if let hs = req["headers"] as? [[String: Any]] {
                for h in hs {
                    let n = (h["name"] as? String ?? "").lowercased()
                    let v = h["value"] as? String ?? ""
                    if n == "cookie" { onekeyCookie = Self.cleanCookieStatic(v) }
                    else if n == "user-agent" { onekeyUA = v }
                }
            }
            break
        }

        // 完全没有可用凭证 → 报错
        guard foundTpl != nil || !foundWxCookie.isEmpty else {
            return (false, "该 HAR 未找到可用凭证：需含一键查密文请求或 wx.10086.cn 签到请求（请确认已 SSL 解密）")
        }

        // 合并已有落盘凭证（避免只导一半把另一套冲掉）
        var conf: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: Self.importURL.path),
           let old = try? Data(contentsOf: Self.importURL),
           let oj = (try? JSONSerialization.jsonObject(with: old)) as? [String: Any] {
            conf = oj
        }
        conf["capturedAt"] = Self.nowString()
        conf["host"] = Self.host
        conf["reqKey"] = reqKey
        conf["respKey"] = respKey
        conf["tokKey"] = tokKey
        conf["iv"] = iv
        conf["salt"] = salt
        conf["xqen"] = "2"
        if let t = foundTpl {
            conf["template"] = t
            conf["cookie"] = onekeyCookie
            conf["ua"] = onekeyUA.isEmpty ? "ChinaMobile/12.5.8 (iPhone; iOS 27.3; Scale/3.00)" : onekeyUA
            conf["source"] = "HAR 导入（一键查密文 + wx 登录态）"
        }
        if !foundWxCookie.isEmpty {
            conf["wxCookie"] = foundWxCookie
            conf["wxUA"] = foundWxUA.isEmpty ? AutoEngine.ua : foundWxUA
        }
        if !foundAutoLoginPlain.isEmpty {
            conf["autoLogin"] = ["url": foundAutoLoginURL, "plain": foundAutoLoginPlain,
                                 "capturedAt": Self.nowString()]
        }
        guard let out = try? JSONSerialization.data(withJSONObject: conf, options: [.prettyPrinted]) else {
            return (false, "凭证写入失败")
        }
        try? out.write(to: Self.importURL, options: .atomic)
        loadSeed()

        var parts: [String] = []
        if let t = foundTpl {
            let tel = t["tel"] as? String ?? ""
            let masked = tel.count >= 7 ? String(tel.prefix(3)) + "****" + String(tel.suffix(4)) : tel
            parts.append("一键查 \(masked)")
        }
        parts.append(foundWxCookie.isEmpty ? "登录态缺失" : "登录态已就绪(\(foundWxCookie.split(separator: ";").count)段)")
        parts.append(foundAutoLoginPlain.isEmpty ? "续期信封缺失" : "续期信封已就绪")
        return (true, parts.joined(separator: " · "))
    }

    /// 提取 wx.10086.cn 登录 Cookie：保留签到接口实际需要的字段
    private static func cleanWxCookie(_ c: String) -> String {
        let keep = ["qwhd_center_router", "QWHD_SESSION_TOKEN", "yx",
                    "JSESSIONID", "UID", "jsessionid-cmcc", "grayscale", "ticketID"]
        let parts = c.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { keep.contains($0.components(separatedBy: "=").first ?? "") }
        return parts.joined(separator: "; ")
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

    /// 供原生自动化引擎使用的登录态：优先 wx.10086.cn 登录 Cookie，
    /// 回退旧版一键查 cookie（历史包兼容，但域名不同通常无效）。
    func authCookie() -> String {
        if !wxCookie.isEmpty { return wxCookie }
        return okConf?["cookie"] as? String ?? ""
    }
    func authUA() -> String? {
        if !wxUA.isEmpty { return wxUA }
        return okConf?["ua"] as? String
    }
    /// v2.21：一键查（clientaccess）专用 Cookie，含 UID。
    /// authCookie() 优先返回 wxCookie（wx.10086.cn 域，无 UID），领券取 UID 必须走这里。
    func onekeyCookie() -> String { okConf?["cookie"] as? String ?? "" }
    func hasWxLogin() -> Bool {
        return wxCookie.contains("qwhd_center_router") && wxCookie.contains("QWHD_SESSION_TOKEN")
    }

    func statusJSON() -> String {
        let d: [String: Any] = [
            "has": hasTemplate(), "capturedAt": capturedAt(),
            "source": okConf?["source"] as? String ?? "", "fromImport": fromImport,
            "wxLogin": hasWxLogin(),
            "autoLogin": !autoLoginPlain.isEmpty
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
    /* v2.19：client.app.coc.10086.cn 的 autoLogin 信封有独立 AES 密钥 */
    private static let lnReqKey = "tVkdaRWRY0ZkV1Vr"
    private static let lnRespKey = "RYV0hCV1lV25KYVJ"
    private static let lnIV = "VjFSQ1ZtVkQxRTlQ"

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

    /// v2.19：一键查会话 410000 时，用 autoLogin 信封现签一张新 JSESSIONID。
    /// 算法对齐活跃项目 margrop/ha-china-mobile 与 mli84/cmcc-auto-checkin。
    private func refreshSession() throws {
        // v2.24：风控静默优先于信封校验，静默期内一次都不发 autoLogin
        if let risk = riskBlockRemaining() {
            throw NSError(domain: "onekey", code: -9,
                          userInfo: [NSLocalizedDescriptionKey:
                            "风控静默中（\(risk.code)，剩余 \(risk.seconds)s），暂不现签"])
        }
        guard !autoLoginPlain.isEmpty else {
            throw NSError(domain: "onekey", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "自动登录信封缺失，请更新 CMCC_BOOTSTRAP"])
        }
        guard let xkObj = (try? JSONSerialization.jsonObject(with: autoLoginPlain.data(using: .utf8)!)) as? [String: Any],
              let xk = xkObj["xk"] as? String, !xk.isEmpty else {
            throw NSError(domain: "onekey", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "自动登录信封 xk 缺失"])
        }
        /* v2.21 关键修复：HAR 实证 autoLogin 走 uamonekeylogin 路径；
           x-sign 用「随机占位 JSESSIONID」拼串，且 Cookie 头必须存在（否则 950102）。
           旧版用 uamrandcodelogin + 字面量 null + 无 Cookie 头 → 真机现签必失败。 */
        if autoLoginURL.contains("uamrandcodelogin") || autoLoginURL.contains("/login") {
            autoLoginURL = "https://client.app.coc.10086.cn/biz-orange/LN/uamonekeylogin/autoLogin"
        }
        let finalURL = autoLoginURL
        guard let url = URL(string: finalURL) else { throw CryptoError.invalidKey }
        let path = url.path
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        let nonce = String(format: "%08d", Int.random(in: 0..<100_000_000))
        let tokenData = try AES128CBC(key: Self.tokKey, iv: Self.iv)
            .encrypt("\(xk)_\(path)_\(ts)_\(nonce)".data(using: .utf8)!)
        let token = tokenData.base64EncodedString()
        let bodyData = try AES128CBC(key: Self.lnReqKey, iv: Self.lnIV)
            .encrypt(autoLoginPlain.data(using: .utf8)!)
        let placeholder = UUID().uuidString
        let headers: [String: String] = [
            "x-qen": "14",
            "Accept": "*/*",
            "Content-Type": "application/Json",
            "Accept-Encoding": "deflate",
            "User-Agent": "ChinaMobile/12.5.5 (iPhone; iOS 26.7.1; Scale/3.00)",
            "x-time": ts,
            "x-nonce": nonce,
            "xs": md5Hex("\(finalURL)_\(autoLoginPlain)_\(Self.salt)"),
            "x-token": token,
            /* v2.21：x-sign 用占位 JSESSIONID 值；HAR 向量验证 x-token/xs/x-sign 三项全匹配 */
            "x-sign": md5Hex("\(token)_\(ts)_\(nonce)_\(placeholder)"),
            "Cookie": "JSESSIONID=\(placeholder); UID=placeholder"
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = bodyData.base64EncodedString().data(using: .utf8)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try URLSession.shared.synchronousDataTask(with: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "onekey", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "自动登录 HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"])
        }
        var cipher = Data(base64Encoded: data)
        if cipher == nil || cipher!.count % 16 != 0 { cipher = data }
        guard let c = cipher, let plain = try? AES128CBC(key: Self.lnRespKey, iv: Self.lnIV).decrypt(c),
              let obj = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else {
            throw NSError(domain: "onekey", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "自动登录响应无法解密"])
        }
        let code = String(describing: obj["retCode"] ?? "")
        guard code == "000000" else {
            markRisk(code)   // v2.24: 214100/214103 落盘静默；其余码不静默
            let desc = String(describing: obj["retDesc"] ?? "")
            throw NSError(domain: "onekey", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "自动登录 \(code) \(desc)".trimmingCharacters(in: .whitespaces)])
        }
        let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        /* v2.21：拼出完整 JSESSIONID 串（含 Comment/Path/HTTPOnly/ticketID/Secure），
           userLoginV2 的 ticket 就是这种完整串，缺字段会 40006。 */
        var parts: [String] = []
        for name in ["JSESSIONID", "UID", "Comment", "Path", "HTTPOnly", "ticketID", "Secure"] {
            if let v = Self.cookieValue(setCookie, key: name) {
                parts.append(v.isEmpty ? name : "\(name)=\(v)")
            }
        }
        guard parts.contains(where: { $0.hasPrefix("JSESSIONID=") }) else {
            throw NSError(domain: "onekey", code: -4,
                          userInfo: [NSLocalizedDescriptionKey: "自动登录未下发 JSESSIONID"])
        }
        let newCookie = parts.joined(separator: "; ")
        okConf?["cookie"] = newCookie
        /* v2.21：现签成功后把完整票据串写进 vault.coc3_ticket，
           AI豆苗/幸运三日签的 SeedAuth.ticket 立即可用，不再 40006。 */
        if let vault = try? Data(contentsOf: Bridge.vaultURL),
           var vj = (try? JSONSerialization.jsonObject(with: vault)) as? [String: Any] {
            vj["coc3_ticket"] = newCookie
            vj["ticketSource"] = "autoLogin"
            if let out = try? JSONSerialization.data(withJSONObject: vj, options: [.prettyPrinted]) {
                try? out.write(to: Bridge.vaultURL, options: .atomic)
            }
        }
        // 落盘，重启后仍可沿用新会话；autoLogin 信封从 bootstrap 顶层继承
        var saved: [String: Any] = okConf ?? [:]
        saved["capturedAt"] = Self.nowString()
        saved["ticketSource"] = "autoLogin"
        if let raw = try? JSONSerialization.data(withJSONObject: saved, options: [.prettyPrinted]) {
            try? raw.write(to: Self.importURL, options: .atomic)
        }
        refreshCooldownUntil = 0
    }

    private func call(path: String, retried: Bool = false) throws -> [String: Any] {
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
        let code = String(describing: obj["retCode"] ?? "")
        /* v2.19：410000 = 一键查会话过期。旧版把 rspBody 空对象当成功 → 首页报「未返回可用数据」。
           现在自动现签新会话并重试一次。 */
        if code == "410000" && !retried {
            let now = Date().timeIntervalSince1970
            if now < refreshCooldownUntil {
                let left = Int(refreshCooldownUntil - now)
                throw NSError(domain: "onekey", code: -8,
                              userInfo: [NSLocalizedDescriptionKey:
                                "会话已过期，自动续期冷却中（\(left)s），稍后重试"])
            }
            do {
                try refreshSession()
            } catch {
                refreshCooldownUntil = Date().timeIntervalSince1970 + 60
                throw NSError(domain: "onekey", code: -8,
                              userInfo: [NSLocalizedDescriptionKey:
                                "会话已过期，自动续期失败：\(error.localizedDescription)。请更新 CMCC_BOOTSTRAP 顶层 autoLogin 信封"])
            }
            return try call(path: path, retried: true)
        }
        if !code.isEmpty && code != "000000" {
            let desc = String(describing: obj["retDesc"] ?? "")
            throw NSError(domain: "onekey", code: -5,
                          userInfo: [NSLocalizedDescriptionKey: "\(code) \(desc)".trimmingCharacters(in: .whitespaces)])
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

    /// 单接口容错：任一接口失败只记 error，不中断其他字段渲染
    private func safeBody(_ path: String, _ out: inout OnekeyData, _ label: String) -> [String: Any] {
        do { return rspBody(try call(path: path)) }
        catch { out.errors.append("\(label)失败：\(error.localizedDescription)"); return [:] }
    }

    func fetch() -> OnekeyData {
        var out = OnekeyData()
        guard hasTemplate() else {
            out.errors.append("未找到一键查凭证模板")
            return out
        }

        /* v2.18：HAR 实证余额在 getPayFeesQueryInfo.rspBody.balance，
           不是 getRealFee.realBalanceFee；旧路径 404 → 整个 fetch 抛异常 → 首页全空。 */
        /* v2.22：原来 try? 把续期失败吞掉，首页只显示后面接口的泛化错误，
           真正的「自动登录信封缺失」被隐藏。改成 safeBody 全量记录。 */
        let fee = safeBody(Self.pFee, &out, "余额")
        if let v = fee["balance"] as? String, !v.isEmpty {
            out.balance = v
            out.month = fee["payAmount"] as? String
        } else {
            /* v2.20：新 HAR 实测官方 App 改走 getAccoutInfo，
               rspBody.accoutQryInfoHis[].accoutQryInfo[].thisMonthBill 即当前余额。 */
            let acc = safeBody(Self.pAcc, &out, "账户余额")
            if let rows = acc["accoutQryInfoHis"] as? [[String: Any]],
               let first = rows.first,
               let infos = first["accoutQryInfo"] as? [[String: Any]],
               let info = infos.first {
                out.balance = info["thisMonthBill"] as? String
                out.month = info["thisMonthEntryBill"] as? String
            }
        }

        /* v2.18：HAR 实证余量是「对象套数组」：
           planRemianFlowListRes.planRemianFlowRes[] / planRemianVoiceListRes.planRemianVoiceInfoRes[]。
           旧代码把外层当数组 → 永远解析不到 → 流量/通话全空。 */
        let qry = safeBody(Self.pQry, &out, "余量")
        if let res = qry["newPlanRemainQryRes"] as? [String: Any] {
            if let flowObj = res["planRemianFlowListRes"] as? [String: Any],
               let flows = flowObj["planRemianFlowRes"] as? [[String: Any]] {
                for g in flows {
                    let type = num(g["flowtype"])
                    let total = num(g["flowSumNum"])
                    let used = num(g["flowUsdNum"])
                    /* v2.23：unit=03 是 MB 不是 KB。GitHub 样本 flowUsdNum=46598.76、
                       usedtotal=45.51 交叉验证：46598.76/1024=45.51 GB。v2.18 除 1024²
                       把流量缩小了 1024 倍（49.39GB 显示成 0.05GB）。 */
                    let div = (g["unit"] as? String ?? "") == "03" ? 1024.0 : 1.0
                    if type == 0 { out.ft = fmt(total / div); out.fu = fmt(used / div) }
                    else if type == 1 { out.dt = fmt(total / div); out.du = fmt(used / div) }
                }
            }
            if let voiceObj = res["planRemianVoiceListRes"] as? [String: Any],
               let voices = voiceObj["planRemianVoiceInfoRes"] as? [[String: Any]] {
                for g in voices {
                    out.ct = fmt(num(g["voiceSumNum"]))
                    out.cu = fmt(num(g["voiceUsdNum"]))
                }
            }
            out.usedTotal = (res["planRemianFlowListRes"] as? [String: Any])?["usedtotal"] as? String
        }
        let plan = safeBody(Self.pPlan, &out, "套餐")
        if let infos = plan["planQryInfos"] as? [[String: Any]] {
            out.planNames = infos.compactMap { $0["curPlanName"] as? String }
            out.packs = infos.count
        }

        let score = safeBody(Self.pScore, &out, "积分")
        out.point = score["pointValue"] as? String

        /* 官方本月共消费 = getNewBills.historyBillInfo[0].realConsumeBill（HAR 实证）。 */
        let bill = safeBody(Self.pBill, &out, "账单")
        if let history = bill["historyBillInfo"] as? [[String: Any]], let first = history.first {
            out.realFee = first["realConsumeBill"] as? String
        }

        out.phone = tpl?["tel"] as? String
        out.updatedAt = Int(Date().timeIntervalSince1970 * 1000)
        /* 至少拿到一个真实字段才算 live，避免全失败还显示成功 */
        out.ok = out.balance != nil || out.ft != nil || out.point != nil || out.realFee != nil
        if !out.ok && out.errors.isEmpty { out.errors.append("一键查三接口均未返回可用数据") }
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
