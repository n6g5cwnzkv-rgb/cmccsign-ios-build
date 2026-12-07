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

    init(vc: ViewController) {
        self.vc = vc
        super.init()
        // SSOService 读取当前 wxCookie 用（super.init 后才能捕获 self）
        OnekeyAuth.currentCookieBlock = { [weak self] in self?.onekey.authCookie() ?? "" }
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
                self.emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[一键登录] " + (ok ? "登录状态已就绪，正在刷新首页数据" : "换票失败，请检查网络或重新导入 HAR")) + ")")
                if ok { self.publishHomeData() }
                self.emit("window.__onLoginDone&&window.__onLoginDone()")
            }
        default:
            break
        }
    }

    /// 一键登录后立即重拉首页真值，H5 通过 [ONEKEY] 日志解析并渲染
    private func publishHomeData() {
        let d = onekey.fetch()
        emit("window.__onLog&&window.__onLog(" + JSONObject.quote("[ONEKEY] " + d.json()) + ")")
        emit("window.__onOnekeyDone&&window.__onOnekeyDone()")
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

    /// 把 SSO 长期凭证状态推给 H5
    func pushSSOStatus() {
        let s = sso.statusJSON()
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
