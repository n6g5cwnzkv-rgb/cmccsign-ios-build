//
//  ViewController.swift
//  UnicomSignApp — 全屏 WKWebView + 原生桥 + 陀螺仪视差
//

import UIKit
import WebKit
import CoreMotion
import UniformTypeIdentifiers

class ViewController: UIViewController, WKUIDelegate, WKNavigationDelegate, UIDocumentPickerDelegate {

    var web: WKWebView!
    private var bridge: Bridge!
    private let motion = CMMotionManager()
    private var lastTilt: TimeInterval = 0

    override func loadView() {
        let config = WKWebViewConfiguration()
        let cc = WKUserContentController()
        bridge = Bridge(vc: self)
        cc.add(bridge, name: "unicom")
        let shim = WKUserScript(source: BridgeShim.source,
                                injectionTime: .atDocumentStart,
                                forMainFrameOnly: true)
        cc.addUserScript(shim)
        config.userContentController = cc

        web = WKWebView(frame: .zero, configuration: config)
        web.uiDelegate = self
        web.navigationDelegate = self
        web.scrollView.isScrollEnabled = true
        web.scrollView.bounces = true
        web.scrollView.decelerationRate = .normal
        web.backgroundColor = UIColor(hex: "#050A1E")
        view = web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if #available(iOS 15.0, *) {
            web.scrollView.contentInsetAdjustmentBehavior = .never
        }
        if let url = Bundle.main.url(forResource: "index",
                                     withExtension: "html",
                                     subdirectory: "assets") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        startTilt()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        bridge.pushStatus()
        bridge.emit("window.__onLog&&window.__onLog('[系统] 联通原生引擎已就绪')")
    }

    // MARK: - 文件导入（HAR / JSON / TXT）
    func presentFilePicker() {
        var types: [UTType] = [.json, .plainText, .text]
        if let har = UTType(filenameExtension: "har") { types.append(har) }
        if let log = UTType(filenameExtension: "log") { types.append(log) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types,
                                                    asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.modalPresentationStyle = .formSheet
        present(picker, animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        bridge.emit("window.__onLog&&window.__onLog('[导入] 已取消选择文件')")
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let name = url.lastPathComponent
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
        bridge.emit("window.UNICOM.importHAR('" + escaped + "')")
        bridge.emit("window.__onLog&&window.__onLog('[导入] 文件 " + name + "')")
    }

    private func startTilt() {
        guard motion.isAccelerometerAvailable else { return }
        motion.accelerometerUpdateInterval = 1.0 / 25.0
        motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let d = data, let self = self else { return }
            let now = Date().timeIntervalSince1970
            if now - self.lastTilt < 0.04 { return }
            self.lastTilt = now
            let x = min(max(d.acceleration.x, -1), 1)
            let y = min(max(d.acceleration.y, -1), 1)
            self.web.evaluateJavaScript(
                "window.__onTilt&&window.__onTilt(\(x),\(y))",
                completionHandler: nil
            )
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        motion.stopAccelerometerUpdates()
    }
}

struct BridgeShim {
    static let source = """
    (function(){
      var LIVE = { status:null, logs:'' };
      function call(method,arg){
        try{ window.webkit.messageHandlers.unicom.postMessage({method:method,arg:arg||''}); }catch(e){}
      }
      function jstr(o){ try{ return JSON.stringify(o||{}); }catch(e){ return '{}'; } }
      window.__onLog = function(line){
        line = String(line);
        LIVE.logs += line + '\\n';
        if (LIVE.logs.length > 30000) LIVE.logs = LIVE.logs.slice(-30000);
        if (window.__renderLog) window.__renderLog(line);
      };
      window.__onStatus = function(s){
        try{ LIVE.status = JSON.parse(s); }catch(e){}
        if (window.__renderStatus) window.__renderStatus(LIVE.status||{});
      };
      window.__onQueryDone = function(s){ if (window.__renderQuery) window.__renderQuery(s); };
      window.__onRunDone = function(s){ if (window.__renderRun) window.__renderRun(s); };
      window.__onSmsDone = function(s){ if (window.__renderSms) window.__renderSms(s); };
      window.__onHarDone = function(s){ if (window.__renderSms) window.__renderSms(s); };
      window.__onVerifyToken = function(s){ if (window.__renderVerifyToken) window.__renderVerifyToken(s); };
      window.__onTokenHelperDone = function(s){ if (window.__renderTokenHelperDone) window.__renderTokenHelperDone(s); };
      window.__onHelperSend = function(s){ if (window.__renderHelperSend) window.__renderHelperSend(s); };
      window.UNICOM = {
        query: function(){ call('query'); return 'OK'; },
        run: function(ids){ call('run', ids||[]); return 'OK'; },
        stop: function(){ call('stop'); return 'OK'; },
        importFile: function(){ call('importFile'); return 'OK'; },
        importHAR: function(t){ call('importHAR', t||''); return 'OK'; },
        setToken: function(t,a,m){ call('setToken', {token:t||'',appId:a||'',mobile:m||''}); return 'OK'; },
        sms: function(step,m,c,rt){ call('sms', {step:step||'send',mobile:m||'',code:c||'',resultToken:rt||''}); return 'OK'; },
        clear: function(){ call('clear'); return 'OK'; },
        openUrl: function(u){ call('openUrl', u||''); return 'OK'; },
        openTokenHelper: function(){ call('openTokenHelper'); return 'OK'; },
        helperAuto: function(step,m,c){ call('helperAuto', {step:step||'send',mobile:m||'',code:c||''}); return 'OK'; },
        status: function(){ return jstr(LIVE.status || {has:false}); },
        logSnapshot: function(){ return LIVE.logs; },
        clearLog: function(){ LIVE.logs=''; return 'OK'; },
        pyInfo: function(){ return '联通原生引擎 v1.6 · 科技梦幻玻璃面板 / 验证码助手自动回填 / HAR / 短信登录 / 双接口余量 / 签到任务中心 / 月签 / 权益超市双特权 / 福利商城九宫格 / 好运开转'; }
      };
    })();
    """
}

extension UIColor {
    convenience init(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var rgb: UInt64 = 0
        Scanner(string: h).scanHexInt64(&rgb)
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
