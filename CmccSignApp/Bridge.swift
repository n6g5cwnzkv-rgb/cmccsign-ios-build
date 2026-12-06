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
    private var running = false

    init(vc: ViewController) { self.vc = vc }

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
        case "overview", "start", "login", "seedRefresh", "relogin", "keepalive":
            // iOS 版不含 Python 自动化链路，明确提示，不伪造执行结果
            emit("window.__onLog&&window.__onLog('[iOS] 该任务需 Python 自动化引擎，iOS 版未打包；首页一键查真值可用')")
            emit("window.__onOverviewDone&&window.__onOverviewDone()")
        default:
            break
        }
    }

    /// 把一键查凭证状态推给 H5 的同步桥
    func pushOnekeyStatus() {
        let s = onekey.statusJSON()
        emit("window.__setIOSStatus&&window.__setIOSStatus('onekeyStatus'," + JSONObject.quote(s) + ")")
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
