//
//  ViewController.swift
//  CmccSignApp iOS — 全屏 WKWebView + CMCC shim + CoreMotion 陀螺仪视差
//

import UIKit
import WebKit
import CoreMotion

class ViewController: UIViewController, WKUIDelegate {

    var web: WKWebView!
    private var bridge: Bridge!
    private let motion = CMMotionManager()
    private var lastTilt: TimeInterval = 0

    override func loadView() {
        let config = WKWebViewConfiguration()
        let cc = WKUserContentController()
        bridge = Bridge(vc: self)
        cc.add(bridge, name: "cmcc")

        // 注入 CMCC shim：把 Android 同步 @JavascriptInterface 映射到 iOS
        // 同步查询类返回本地状态；异步任务通过 messageHandler 派发到 Swift
        let shim = WKUserScript(source: BridgeShim.source, injectionTime: .atDocumentStart,
                                forMainFrameOnly: true)
        cc.addUserScript(shim)
        config.userContentController = cc

        web = WKWebView(frame: .zero, configuration: config)
        web.uiDelegate = self
        web.scrollView.isScrollEnabled = false
        web.backgroundColor = UIColor(hex: "#050A1E")
        view = web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "assets") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        startTilt()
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
            self.web.evaluateJavaScript("window.__onTilt&&window.__onTilt(\(x),\(y))",
                                        completionHandler: nil)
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
      function call(method,arg){
        try{ window.webkit.messageHandlers.cmcc.postMessage({method:method,arg:arg||''}); }catch(e){}
      }
      var prefs = {
        workbenchName: '星轨工作台',
        gold: {exchange:false, price:false},
        auto: true,
        boot: {ok:true, platform:'ios'},
        credential: {phone:'187****0309'},
        ticket: {logged:true, renewedAt:Date.now()},
        longterm: {ok:true, refreshedAt:Date.now()},
        seed: {ok:true, importedAt:Date.now()},
        webhall: {logged:false},
        logs: ''
      };
      function j(o){ return JSON.stringify(o); }
      window.CMCC = {
        // ---- 异步任务 ----
        onekey: function(){ call('onekey'); return 'OK'; },
        onekeyHar: function(){ call('onekeyHar'); return 'OK'; },
        overview: function(){ call('overview'); return 'OK'; },
        start: function(){ call('start'); return 'OK'; },
        stop: function(){ return 'OK'; },
        login: function(){ call('login'); return 'OK'; },
        relogin: function(){ call('relogin'); return 'OK'; },
        seedRefresh: function(){ call('seedRefresh'); return 'OK'; },
        keepalive: function(){ call('keepalive'); return 'OK'; },
        importFile: function(){ call('importFile'); return 'OK'; },
        importSeed: function(){ return 'OK:seed'; },
        openOfficial: function(u){ call('openOfficial', u); return 'OK'; },
        openWebHall: function(){ call('openWebHall',''); return 'OK'; },
        // ---- 同步查询 ----
        boot: function(){ return j(prefs.boot); },
        onekeyStatus: function(){ return j({has:true, capturedAt:'内置种子', source:'iOS 内置', fromImport:false}); },
        backgroundData: function(){ return ''; },
        goldConfig: function(){ return j(prefs.gold); },
        logSnapshot: function(){ return prefs.logs; },
        longTermStatus: function(){ return j(prefs.longterm); },
        pyInfo: function(){ return 'iOS Native · Swift 3D 视差版'; },
        seedStatus: function(){ return j(prefs.seed); },
        ticketStatus: function(){ return j(prefs.ticket); },
        webHallStatus: function(){ return j(prefs.webhall); },
        workbenchName: function(){ return prefs.workbenchName; },
        // ---- 同步设置 ----
        clearBackground: function(){ return 'OK'; },
        clearCredential: function(){ return 'OK'; },
        clearLog: function(){ prefs.logs=''; return 'OK'; },
        clearWebHall: function(){ return 'OK'; },
        markLogin: function(){ return 'OK'; },
        setAutoCheck: function(v){ prefs.auto=!!v; return 'OK'; },
        setGoldConfig: function(s){ try{ prefs.gold=JSON.parse(s); }catch(e){} return 'OK'; },
        setWorkbenchName: function(n){ prefs.workbenchName=n; return 'OK'; },
        saveCredential: function(){ return 'OK'; },
        pickBackground: function(){ return 'OK'; },
        // ---- 滑动认证（iOS 用简化触控，不阻塞 UI）----
        slideChallenge: function(){ return String(Date.now()); },
        verifySlide: function(){ return 'OK'; }
      };
      // 拦截日志，供 logSnapshot 使用
      var oldLog = window.__onLog;
      window.__onLog = function(line){
        prefs.logs += String(line) + '\\n';
        if (prefs.logs.length > 20000) prefs.logs = prefs.logs.slice(-20000);
        if (oldLog) oldLog(line);
      };
    })();
    """
}

extension UIColor {
    convenience init(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var rgb: UInt64 = 0
        Scanner(string: h).scanHexInt64(&rgb)
        self.init(red: CGFloat((rgb >> 16) & 0xFF)/255,
                  green: CGFloat((rgb >> 8) & 0xFF)/255,
                  blue: CGFloat(rgb & 0xFF)/255, alpha: 1)
    }
}
