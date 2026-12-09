//
//  Bridge.swift
//  UnicomSignApp — WKWebView JSBridge
//  异步任务走原生 Swift，结果以 JSON 字符串回调 H5
//

import Foundation
import WebKit
import UIKit

class Bridge: NSObject, WKScriptMessageHandler {
    weak var vc: ViewController?
    private let sess = UnicomSession.shared
    private let sms = SMSLogin.shared
    private let engine = AutoEngine()
    private let market = MarketService()
    private var running = false
    private var helperAppId = ""

    init(vc: ViewController) {
        self.vc = vc
        super.init()
        sess.onLog = { [weak self] line in
            self?.emit("window.__onLog(" + Self.quote(line) + ")")
        }
    }

    // MARK: - JS 回调
    func emit(_ js: String) {
        DispatchQueue.main.async { [weak self] in
            self?.vc?.web.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func push(_ fn: String, _ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let s = String(data: d, encoding: .utf8) else { return }
        emit("window." + fn + "(" + Self.quote(s) + ")")
    }

    private static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if ch.value < 0x20 {
                    out += String(format: "\\u%04x", ch.value)
                } else {
                    out.unicodeScalars.append(ch)
                }
            }
        }
        return out + "\""
    }

    func pushStatus() { push("__onStatus", sess.status()) }

    // MARK: - 消息入口
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let m = body["method"] as? String else { return }
        let arg = body["arg"]

        switch m {
        case "query":
            guard !running else { sess.log("[一键查] 正在执行中…"); return }
            running = true
            sess.log("[一键查] 请求联通余量接口…")
            background({
                if self.sess.mobile.isEmpty || self.sess.ecsToken.isEmpty {
                    _ = self.sess.onlineLogin()
                }
                return self.sess.queryOverview()
            }, done: "__onQueryDone")

        case "run":
            var ids: [String] = []
            if let arr = arg as? [String] { ids = arr }
            else if let dict = arg as? [String: Any] {
                if let a = dict["ids"] as? [String] { ids = a }
            }
            guard !ids.isEmpty else {
                sess.log("[任务] 没有勾选任务")
                push("__onRunDone", ["ok": false, "results": []])
                return
            }
            guard !running else { sess.log("[任务] 正在执行中…"); return }
            running = true
            sess.log("[任务] 开始执行 \(ids.count) 项")
            background({ self.engine.run(ids: ids) }, done: "__onRunDone")

        case "stop":
            engine.stop()
            sess.log("[任务] 已请求停止，当前项完成后收工")

        case "importFile":
            DispatchQueue.main.async { [weak self] in self?.vc?.presentFilePicker() }

        case "importHAR":
            let text = (arg as? String) ?? ""
            let lines = sess.importHAR(text, name: "粘贴内容")
            if sess.hasCredential() {
                _ = sess.onlineLogin()
                sess.log("[HAR] 凭证已就绪，可点一键查")
            }
            pushStatus()
            push("__onHarDone", ["ok": sess.hasCredential(), "lines": lines])

        case "setToken":
            guard let d = arg as? [String: Any] else { return }
            let t = "\(d["token"] ?? "")"
            let a = "\(d["appId"] ?? "")"
            let m = "\(d["mobile"] ?? "")"
            guard !t.isEmpty else { sess.log("[凭证] token_online 不能为空"); return }
            sess.setCredential(
                token: t,
                appId: a.isEmpty ? UCrypto.appId() : a,
                mobile: m,
                cookie: ""
            )
            _ = sess.onlineLogin()
            pushStatus()
            push("__onSmsDone", ["ok": true, "msg": "凭证已保存"])

        case "sms":
            guard let d = arg as? [String: Any] else { return }
            let step = "\(d["step"] ?? "send")"
            let m = "\(d["mobile"] ?? "")"
            let c = "\(d["code"] ?? "")"
            let rt = "\(d["resultToken"] ?? "")"
            background({
                if step == "send" { return self.sms.sendSMS(mobile: m, resultToken: rt) }
                return self.sms.login(code: c)
            }, done: "__onSmsDone")
            if step == "login" {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) {
                    self.pushStatus()
                }
            }

        case "helperAuto":
            // 原生直调在线助手 API: 发码 / 用短信码登录并自动回填凭证
            guard let d = arg as? [String: Any] else { return }
            let step = "\(d["step"] ?? "send")"
            let phone = "\(d["mobile"] ?? "")"
            let smsCode = "\(d["code"] ?? "")"
            if helperAppId.isEmpty { helperAppId = UCrypto.appId() }
            let base = TokenHelperViewController.helperURL
            let payload: [String: Any] = step == "send"
                ? ["phone": phone, "appid": helperAppId, "resultToken": ""]
                : ["phone": phone, "code": smsCode, "appid": helperAppId]
            let url = base + "?action=" + (step == "send" ? "send" : "login")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self = self else { return }
                let r = self.sess.request("POST", url, json: payload,
                                          headers: ["Content-Type": "application/json"],
                                          cookieOverride: "")
                if step == "send" {
                    let j = r.json as? [String: Any] ?? [:]
                    let ok = "\(j["status"] ?? "")" == "success"
                    let msg = "\(j["msg"] ?? (ok ? "验证码已发送" : "发送失败"))"
                    self.sess.log("[助手] \(msg)")
                    self.push("__onHelperSend", ["ok": ok, "msg": msg])
                    if !ok { self.openHelperPage() }
                } else {
                    let j = r.json as? [String: Any] ?? [:]
                    guard "\(j["status"] ?? "")" == "success",
                          let c = TokenHelperViewController.parse("\(j["full"] ?? "")") else {
                        let msg = "\(j["msg"] ?? "助手登录失败")"
                        self.sess.log("[助手] \(msg)")
                        self.push("__onTokenHelperDone", ["ok": false, "msg": msg])
                        return
                    }
                    self.sess.setCredential(token: c.0, appId: c.1, mobile: c.2, cookie: "")
                    _ = self.sess.onlineLogin()
                    self.sess.log("[助手] 短信验证码登录成功，凭证已自动回填")
                    self.pushStatus()
                    self.push("__onTokenHelperDone", [
                        "ok": true, "token": c.0, "appId": c.1,
                        "mobile": c.2, "ecs": c.3
                    ])
                }
            }

        case "openTokenHelper":
            self.openHelperPage()

        case "openTokenHelperLegacy":
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let host = self.vc else { return }
                let helper = TokenHelperViewController()
                helper.modalPresentationStyle = .fullScreen
                helper.onCredential = { [weak self] token, appId, mobile, ecs in
                    guard let self = self else { return }
                    self.sess.setCredential(
                        token: token,
                        appId: appId.isEmpty ? UCrypto.appId() : appId,
                        mobile: mobile,
                        cookie: ""
                    )
                    _ = self.sess.onlineLogin()
                    self.sess.log("[凭证] 在线助手已回填 token_online，正在换取 ecs_token")
                    self.pushStatus()
                    self.push("__onTokenHelperDone", [
                        "ok": true, "token": token, "appId": appId,
                        "mobile": mobile, "ecs": ecs
                    ])
                }
                host.present(helper, animated: true)
            }

        case "clear":
            sess.clear()
            pushStatus()
            push("__onSmsDone", ["ok": true, "msg": "已清空本机凭证"])

        case "openUrl":
            let raw = (arg as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let url = VerifyViewController.normalize(raw)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let host = self.vc, let url = url else { return }
                let verify = VerifyViewController(url: url)
                verify.mobile = self.sms.mobileForVerify
                verify.onToken = { [weak self] token, link in
                    self?.push("__onVerifyToken", ["token": token, "url": link])
                }
                host.present(verify, animated: true)
            }

        default:
            break
        }
    }

    private func openHelperPage() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let host = self.vc else { return }
            let helper = TokenHelperViewController()
            helper.modalPresentationStyle = .fullScreen
            helper.onCredential = { [weak self] token, appId, mobile, ecs in
                guard let self = self else { return }
                self.sess.setCredential(
                    token: token,
                    appId: appId.isEmpty ? UCrypto.appId() : appId,
                    mobile: mobile,
                    cookie: ""
                )
                _ = self.sess.onlineLogin()
                self.sess.log("[凭证] 在线助手已回填 token_online，正在换取 ecs_token")
                self.pushStatus()
                self.push("__onTokenHelperDone", [
                    "ok": true, "token": token, "appId": appId,
                    "mobile": mobile, "ecs": ecs
                ])
            }
            host.present(helper, animated: true)
        }
    }

    private func background(_ work: @escaping () -> [String: Any],
                            done: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = work()
            DispatchQueue.main.async { [weak self] in
                self?.running = false
                self?.push(done, result)
                self?.pushStatus()
            }
        }
    }
}
