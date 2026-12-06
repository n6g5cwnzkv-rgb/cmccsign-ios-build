//
//  Bridge.swift
//  CmccSignApp iOS — WKWebView JSBridge
//  同步方法走本地状态（shim 注入），异步任务（一键查）走原生 Swift + 回调推回 H5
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
            guard !running else { emit("window.__onOnekeyDone&&window.__onOnekeyDone()"); return }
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
        case "onekeyHar":
            // iOS 无本地文件选择器读取 HAR 文本桥；提示用内置模板
            emit("window.__onLog&&window.__onLog('[一键查] iOS 使用内置凭证模板，更新请在 Mac 侧重编')")
            emit("window.__onOnekeyHarDone&&window.__onOnekeyHarDone()")
        case "openOfficial", "openWebHall":
            if let u = body["arg"] as? String, let url = URL(string: u) {
                DispatchQueue.main.async { UIApplication.shared.open(url, options: [:], completionHandler: nil) }
            }
        case "importFile":
            emit("window.__onLog&&window.__onLog('[导入] iOS 版请在 Mac 编译前替换 assets/seed.json')")
        case "overview", "start", "login", "seedRefresh", "relogin", "keepalive":
            // iOS 版不含 Python 自动化链路，明确提示，不伪造执行结果
            emit("window.__onLog&&window.__onLog('[iOS] 该任务需 Python 自动化引擎，iOS 版未打包；首页一键查真值可用')")
            emit("window.__onOverviewDone&&window.__onOverviewDone()")
        default:
            break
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
