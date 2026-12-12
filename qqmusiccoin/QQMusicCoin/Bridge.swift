//
//  Bridge.swift — H5 <-> Native 桥
//
import Foundation
import WebKit

class Bridge: NSObject, WKScriptMessageHandler {
    weak var vc: ViewController!
    init(vc: ViewController) { self.vc = vc }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "qm", let s = message.body as? String else { return }
        // 日志类消息直接转发给 H5 显示（带前缀 [ 的走日志通道）
        if s.hasPrefix("[") {
            emit("window.__onLog&&window.__onLog(" + jsq(s) + ")")
            return
        }
        // 命令：cmd:payload
        let parts = s.split(separator: ":", maxSplits: 1)
        let cmd = String(parts[0])
        let payload = parts.count > 1 ? String(parts[1]) : ""
        switch cmd {
        case "importHAR":
            vc.presentFilePicker(mode: "har")
        case "importBG":
            vc.presentFilePicker(mode: "bg")
        case "openCoinCenter":
            vc.loadCoinCenter(cookie: payload)
        case "loadLocal":
            vc.loadLocalPanel()
        case "getCookie":
            let ck = vc.savedCookie() ?? ""
            emit("window.__onCookie&&window.__onCookie(" + jsq(ck) + ")")
        case "saveCookie":
            vc.saveCookie(payload)
            emit("window.__onLog&&window.__onLog('[抓包] Cookie 已保存')")
        case "setVer":
            vc.setSkin(payload)   // original | custom
        case "tap":
            vc.web.evaluateJavaScript("window.__qm&&window.__qm.tap()") { r, _ in
                if let r = r { self.emit("window.__onLog&&window.__onLog('[手动] "+String(describing:r)+"')") }
            }
        case "eval":
            // 在本地面板里控制金币中心页面中的引擎
            vc.web.evaluateJavaScript(payload, completionHandler: nil)
        case "status":
            vc.web.evaluateJavaScript("window.__qm&&window.__qm.status()") { r, _ in
                if let r = r {
                    self.emit("window.__onStatus&&window.__onStatus(" + self.jsq(String(describing: r)) + ")")
                }
            }
        case "saveCfg":
            vc.saveSkinConfig(payload)
        default:
            break
        }
    }

    /// 在 web 上执行 JS 字符串
    func emit(_ js: String) {
        vc.web.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 把 H5 注入的任务日志显示出来（原样调用全局函数）
    func log(_ s: String) {
        emit("window.__onLog&&window.__onLog(" + jsq(s) + ")")
    }

    /// JS 字符串字面量安全转义
    func jsq(_ s: String) -> String {
        var o = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            case "\r": o += "\\r"
            default: o.unicodeScalars.append(ch)
            }
        }
        return o + "\""
    }
}
