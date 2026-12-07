//
//  Bridge.swift
//  CmccSignApp iOS — WKWebView JSBridge
//  同步方法走本地状态（shim 注入），异步任务（一键查）走原生 Swift + 回调推回 H5
//  v2.10: importFile/onekeyHar 接真 HAR 解析；状态由 __setIOSStatus 推送
//

import Foundation
import WebKit

class Bridge: NSObject, WKScriptMessageHandler {
    weak var vc: ViewController?
    let onekey = OnekeyService()
    let sso = SSOService()
    private var running = false
    private var engine: AutoEngine?

    // ===== v2.16：像官方 APP 一样自动续期 =====
    /// v2.18：保险库落盘（coc3_ticket / state / cookie），Documents 沙盒不上传
    static let vaultURL: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        .appendingPathComponent("vault.json")

    private static let renewInterval: TimeInterval = 30 * 60
    private var renewTimer: Timer?
    private var renewStarted = false
    private var lastRenewSuccess: TimeInterval = 0
    private var autoRenewEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "cmcc_auto_renew") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cmcc_auto_renew") }
    }

    init(vc: ViewController) {
        self.vc = vc
        super.init()
        // SSOService 读取当前 wxCookie 用（super.init 后才能捕获 self）
        OnekeyAuth.currentCookieBlock = { [weak self] in self?.onekey.authCookie() ?? "" }
        // v2.21：领券中心取 UID 用一键查域名 Cookie，不能用 wxCookie
        OnekeyAuth.onekeyCookieBlock = { [weak self] in self?.onekey.onekeyCookie() ?? "" }
        // AI豆苗：优先保险库里用户导入的 coc3_ticket，回退 SSO 长期凭证的 JSESSIONID 串
        SeedAuth.ticketBlock = { [weak self] in
            if let raw = try? Data(contentsOf: Bridge.vaultURL),
               let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
               let t = j["coc3_ticket"] as? String, !t.isEmpty { return t }
            return self?.sso.ticket() ?? ""
        }
        sso.onLog = { [weak self] line in
            self?.emit("window.__onLog&&window.__onLog(" + JSONObject.quote(line) + ")")
        }
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let m = body["method"] as? String else { return }
        switch m {
        case "onekey":
            guard !running else { emit("window.__onLog&&window.__onLog('[一键查] 正在执行中…')"); return }
            running = true
            emit("window.__onLog&&window.__onLog('[一键查] 直连 clientaccess 三接口…')")
            DispatchQueue.global(qos: .userInitiated).async {
                let d = self.onekey.fetch()
                DispatchQueue.main.async {
                    self.running = false
                    let q = JSONObject.quote("[ONEKEY] " + d.json())
                    self.emit("window.__onLog&&window.__onLog(" + q + ")")
                    self.emit("window.__onOnekeyDone&&window.__onOnekeyDone()")
                }
            }
        case "importFile":
            DispatchQueue.main.async { [weak self] in self?.vc?.presentFilePicker() }
        case "onekeyHar":
            // 重新载入已落盘的凭证并回报真实状态
            onekey.reload()
            pushOnekeyStatus()
            if onekey.hasTemplate() {
                emit("window.__onLog&&window.__onLog('[一键查] 凭证模板已就绪，重新拉取真实数据…')")
                emit("window.__onOnekeyHarDone&&window.__onOnekeyHarDone()")
            } else {
                emit("window.__onLog&&window.__onLog('[一键查] 尚无凭证模板：请到「我的」导入 HAR 抓包')")
            }
        case "openOfficial", "openWebHall":
            if let u = body["arg"] as? String, let url = URL(string: u) {
                DispatchQueue.main.async { UIApplication.shared.open(url, options: [:], completionHandler: nil) }
            }
        case "overview":
            withEngine({ $0.overview() }, done: "__onOverviewDone")
        case "start":
            var ids: [String] = []
            var dry = false
            if let a = body["arg"] as? [String: Any] {
                if let arr = a["ids"] as? [String] { ids = arr }
                else if let s = a["ids"] as? String { ids = Self.parseArray(s) ?? [] }
                dry = (a["dry"] as? Bool) ?? false
            } else if let s = body["arg"] as? String {
                ids = Self.parseArray(s) ?? []
            }
            guard !ids.isEmpty else {
                emit("window.__onLog&&window.__onLog('[任务] 没有勾选任务')")
                emit("window.__onDone&&window.__onDone()")
                return
            }
            withEngine({ $0.run(ids: ids, dryRun: dry) }, done: "__onDone")
        case "stop":
            engine?.stop()
            emit("window.__onLog&&window.__onLog('[任务] 已请求停止，当前项完成后收工')")
        case "login":
            withEngine({ e in _ = e.validate() }, done: "__onLoginDone")
        case "relogin":
            ssoRefreshThen { [weak self] ok in
                guard let self = self else { return }
                if ok { self.emit("window.__onLog&&window.__onLog('[续期] 登录态已刷新，无需重新抓包')") }
                else { self.withEngine({ $0.relogin() }, done: nil) }
                self.emit("window.__onLoginDone&&window.__onLoginDone()")
            }
        case "keepalive":
            ssoRefreshThen { [weak self] ok in
                guard let self = self else { return }
                if ok { self.emit("window.__onLog&&window.__onLog('[保活] 票据已续期')") }
                else { self.withEngine({ $0.keepalive() }, done: nil) }
                self.emit("window.__onLoginDone&&window.__onLoginDone()")
            }
        case "saveCredential":
            // v2.18：H5「保险库」的 coc3_ticket 真落盘（此前 shim 是空壳，导致豆苗只能用过期的 SSO ticket）
            if let a = body["arg"] as? [String: Any],
               let coc3 = a["coc3"] as? String, !coc3.isEmpty {
                let u = Self.vaultURL
                var j: [String: Any] = (try? JSONSerialization.jsonObject(with: Data(contentsOf: u))) as? [String: Any] ?? [:]
                j["coc3_ticket"] = coc3
                if let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]) {
                    try? d.write(to: u, options: .atomic)
                    SeedAuth.ticketBlock = { coc3 }
                    emit("window.__onLog&&window.__onLog('[保险库] AI豆苗 ticket 已更新')")
                }
            }
            emit("window.__onImportDone&&window.__onImportDone()")
        case "seedRefresh":
            withEngine({ $0.seedRefresh() }, done: "__onOverviewDone")
        case "ssoHarImport":
            // 从 HAR 提取长期凭证（独立于一键查/签到 cookie）
            if let text = body["arg"] as? String {
                let r = sso.extractFromHAR(text)
                emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[SSO] " + r.summary) + ")")
                if r.ok { pushOnekeyStatus(); emit("window.__onImportDone&&window.__onImportDone()") }
            }
        case "ssoRefresh":
            ssoRefreshThen { [weak self] ok in
                guard let self = self else { return }
                self.emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[一键登录] " + (ok ? "登录状态已就绪，正在刷新首页数据" : "换票失败；首页仍独立拉取一键查数据")) + ")")
                self.refreshHome()
                self.emit("window.__onLoginDone&&window.__onLoginDone()")
            }
        case "setAutoRenew":
            if let on = body["arg"] as? Bool {
                autoRenewEnabled = on
                if on { startAutoRenew() }
                self.pushSSOStatus()
                emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[自动续期] " + (on ? "已开启 · 每 30 分钟自动换票" : "已关闭")) + ")")
            }
        default:
            break
        }
    }

    /// 拉首页真值并推给 H5。无论成功失败都推 [ONEKEY]（带 errors），
    /// 首页不再因 SSO 换票失败而永远空白。一键查走 clientaccess 域，与 wx SSO 独立。
    private func publishHomeData() {
        let d = onekey.fetch()
        if !d.ok && d.errors.isEmpty {
            var e = d
            e.errors = ["一键查未返回数据：会话现签失败或凭证过期，请更新 CMCC_BOOTSTRAP secret"]
            emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[ONEKEY] " + e.json()) + ")")
        } else {
            emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[ONEKEY] " + d.json()) + ")")
        }
        emit("window.__onOnekeyDone&&window.__onOnekeyDone()")
    }

    /// 供页面就绪 / 自动续期无条件调用：后台拉首页，不依赖 SSO 换票结果
    func refreshHome() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.publishHomeData()
        }
    }

    /// SSO 动态换票：成功后把新 cookie 写回 onekey 的 wxCookie
    private func ssoRefreshThen(_ completion: @escaping (Bool) -> Void) {
        guard sso.hasCredential() else { completion(false); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { completion(false); return }
            let r = self.sso.refresh()
            if r.ok && !r.cookie.isEmpty {
                DispatchQueue.main.async {
                    self.onekey.setWxCookie(r.cookie)
                    self.pushOnekeyStatus()
                }
            }
            completion(r.ok)
        }
    }

    // MARK: - v2.16 自动续期（对齐官方 APP：启动即续 / 周期滑动 / 回前台补续）

    /// 页面就绪后调用。启动立即换一次票并刷首页，之后每 30 分钟滑动续期。
    func startAutoRenew() {
        guard !renewStarted else { return }
        renewStarted = true
        // 首页一键查无条件先拉一次，不依赖 SSO 凭证（凭证过期时首页也能显示诊断）
        refreshHome()
        guard autoRenewEnabled, sso.hasCredential() else { return }
        emit("window.__onLog&&window.__onLog('[自动续期] 已启动 · 启动即换票，每 30 分钟滑动续期')")
        renewNow(silent: false)
        renewTimer = Timer.scheduledTimer(withTimeInterval: Self.renewInterval, repeats: true) { [weak self] _ in
            self?.renewNow(silent: true)
        }
        // 回前台时若距上次成功 > 间隔，立即补续（iOS 后台定时器会被挂起）
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            let gap = Date().timeIntervalSince1970 - self.lastRenewSuccess
            if gap >= Self.renewInterval { self.renewNow(silent: true) }
        }
    }

    /// 真正执行一次自动换票。silent=周期/回前台触发，不弹 toast 只记日志。
    private func renewNow(silent: Bool) {
        guard autoRenewEnabled, sso.hasCredential() else { return }
        if !silent {
            emit("window.__onLog&&window.__onLog('[自动续期] 正在自动换票并刷新首页…')")
        }
        ssoRefreshThen { [weak self] ok in
            guard let self = self else { return }
            if ok {
                self.lastRenewSuccess = Date().timeIntervalSince1970
                if !silent {
                    self.emit("window.__onLog&&window.__onLog('[自动续期] 换票成功 · 正在刷新首页')")
                }
            } else if !silent {
                self.emit("window.__onLog&&window.__onLog('[自动续期] 换票失败，将按周期重试；首页仍独立拉取')")
            }
            // 首页一键查走独立域，无论 SSO 换票成败都拉一次，避免首页空白
            self.refreshHome()
            self.pushSSOStatus()
        }
    }

    private static func parseArray(_ s: String) -> [String]? {
        guard let d = s.data(using: .utf8),
              let a = (try? JSONSerialization.jsonObject(with: d)) as? [Any] else { return nil }
        return a.compactMap { $0 as? String }
    }

    /// 统一派发原生自动化任务：后台执行，日志回推 H5，结束后触发对应回调
    private func withEngine(_ work: @escaping (AutoEngine) -> Void, done: String?) {
        let e = AutoEngine(cookie: onekey.authCookie(), ua: onekey.authUA(), wxLogin: onekey.hasWxLogin())
        e.onLog = { [weak self] line in
            guard let self = self else { return }
            self.emit("window.__onLog&&window.__onLog(" + JSONObject.quote(line) + ")")
        }
        engine = e
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            work(e)
            if let d = done {
                self.emit("window." + d + "&&window." + d + "()")
            }
        }
    }

    /// 把一键查凭证状态推给 H5 的同步桥
    func pushOnekeyStatus() {
        let s = onekey.statusJSON()
        emit("window.__setIOSStatus&&window.__setIOSStatus('onekeyStatus'," + JSONObject.quote(s) + ")")
    }

    /// 把 SSO 长期凭证状态推给 H5（含自动续期开关与下次续期倒计时）
    func pushSSOStatus() {
        var d: [String: Any] = [:]
        if let raw = sso.statusJSON().data(using: .utf8),
           let j = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            d = j
        }
        d["autoRenew"] = autoRenewEnabled
        d["autoOn"] = autoRenewEnabled
        if lastRenewSuccess > 0 {
            let next = lastRenewSuccess + Self.renewInterval
            let left = max(0, Int(next - Date().timeIntervalSince1970))
            d["nextRenewIn"] = left
            d["autoText"] = "自动续期 ON · 下次约 \(left / 60) 分后"
        } else {
            d["nextRenewIn"] = 0
            d["autoText"] = autoRenewEnabled ? "自动续期 ON · 待首次换票" : "自动续期 OFF"
        }
        let s = (try? JSONSerialization.data(withJSONObject: d, options: []))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false}"
        emit("window.__setIOSStatus&&window.__setIOSStatus('ssoStatus'," + JSONObject.quote(s) + ")")
    }

    /// 处理 UIDocumentPicker 选中的文件：HAR / cookie.txt / onekey.json
    func handleImportedFile(text: String, name: String) {
        let lower = name.lowercased()
        if lower.hasSuffix(".json") {
            // 直接是 onekey.json / seed.json
            if onekey.importJSON(text) {
                pushOnekeyStatus()
                emit("window.__onLog&&window.__onLog('[导入] " + JSONObject.quote(name) + " 凭证已载入')")
                emit("window.__onImportDone&&window.__onImportDone()")
            } else {
                emit("window.__onLog&&window.__onLog('[导入] JSON 内未找到有效的一键查凭证模板')")
            }
            return
        }
        // HAR / txt：走 HAR 解析（解出密文请求里的 template + cookie）
        let r = onekey.importHAR(text)
        if r.ok {
            pushOnekeyStatus()
            emit("window.__onLog&&window.__onLog('[导入] " + JSONObject.quote(r.summary) + "')")
            emit("window.__onImportDone&&window.__onImportDone()")
        } else {
            emit("window.__onLog&&window.__onLog('[导入] " + JSONObject.quote(r.summary) + "')")
        }
        // v2.14：同一份 HAR 里若含 SSO 登录请求，顺带提取长期凭证（免反复抓包）
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let sr = self.sso.extractFromHAR(text)
            self.emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[SSO] " + sr.summary) + ")")
            self.pushSSOStatus()
        }
    }

    func emit(_ js: String) {
        DispatchQueue.main.async { [weak self] in
            self?.vc?.web.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

/// 轻量 JSON 字符串转义（与 NSJSONSerialization 等价，用于日志行）
struct JSONObject {
    static func quote(_ s: String) -> String {
        let d = try? JSONSerialization.data(withJSONObject: [s], options: [])
        guard let data = d, let str = String(data: data, encoding: .utf8),
              str.count >= 2 else { return "\"\"" }
        return String(str.dropFirst().dropLast())
    }
}
