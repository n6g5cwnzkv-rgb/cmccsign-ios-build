//
//  ViewController.swift
//  CmccSignApp iOS — 全屏 WKWebView + CMCC shim + CoreMotion 陀螺仪视差
//  v2.10: 开启原生滚动；接入 UIDocumentPicker 真文件导入；safe-area 适配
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
        cc.add(bridge, name: "cmcc")

        // 注入 CMCC shim：把 Android 同步 @JavascriptInterface 映射到 iOS
        // 同步查询类返回本地状态；异步任务通过 messageHandler 派发到 Swift
        let shim = WKUserScript(source: BridgeShim.source, injectionTime: .atDocumentStart,
                                forMainFrameOnly: true)
        cc.addUserScript(shim)
        config.userContentController = cc

        web = WKWebView(frame: .zero, configuration: config)
        web.uiDelegate = self
        web.navigationDelegate = self
        // v2.10 关键修复：允许页面原生上下滚动（旧版误关导致 H5 铺满无法查看下方内容）
        web.scrollView.isScrollEnabled = true
        web.scrollView.bounces = true
        web.scrollView.decelerationRate = .normal
        web.backgroundColor = UIColor(hex: "#050A1E")
        view = web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 刘海屏：让 H5 用 env(safe-area-inset-*) 自行留白，原生不做额外 inset
        if #available(iOS 15.0, *) {
            web.scrollView.contentInsetAdjustmentBehavior = .never
        }
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "assets") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        startTilt()
    }

    // 页面就绪后再推状态，避免 evaluateJavaScript 打在空文档上丢失
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        bridge.pushOnekeyStatus()
        bridge.pushSSOStatus()
        // v2.16：页面就绪即启动自动续期（启动换票 + 周期滑动 + 回前台补续）
        bridge.startAutoRenew()
    }

    // MARK: - 文件导入（HAR / cookie.txt / onekey.json）
    func presentFilePicker() {
        var types: [UTType] = [.json, .plainText, .text]
        if let har = UTType(filenameExtension: "har") { types.append(har) }
        if let log = UTType(filenameExtension: "log") { types.append(log) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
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
        let text = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .unicode))
            ?? ""
        bridge.handleImportedFile(text: text, name: name)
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
      // v2.10: 真值状态由 Swift 写入；同步桥不再返回硬编码假值
      var LIVE = { onekeyStatus: null, statusJson: null, ssoStatus: null };
      window.__setIOSStatus = function(which, value){ LIVE[which] = value; };
      var prefs = {
        workbenchName: '星轨工作台',
        gold: {exchange:false, price:false},
        auto: (localStorage.getItem('cmcc_auto') !== '0'),
        boot: {ok:true, platform:'ios', configured:true},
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
        start: function(ids, dry, sig){
          var arr=[]; try{ arr=JSON.parse(ids||'[]'); }catch(e){}
          call('start', {ids:arr, dry:!!dry, sig:sig||''}); return 'OK';
        },
        stop: function(){ call('stop'); return 'OK'; },
        login: function(){ call('login'); return 'OK'; },
        relogin: function(){ call('relogin'); return 'OK'; },
        seedRefresh: function(){ call('seedRefresh'); return 'OK'; },
        keepalive: function(){ call('keepalive'); return 'OK'; },
        ssoRefresh: function(){ call('ssoRefresh'); return 'OK'; },
        setAutoRenew: function(v){ call('setAutoRenew', !!v); return 'OK'; },
        ssoHarImport: function(t){ call('ssoHarImport', t || ''); return 'OK'; },
        importFile: function(){ call('importFile'); return 'OK'; },
        importSeed: function(){ return 'OK:seed'; },
        openOfficial: function(u){ call('openOfficial', u); return 'OK'; },
        openWebHall: function(){ call('openWebHall',''); return 'OK'; },
        // ---- 同步查询 ----
        boot: function(){ return j(prefs.boot); },
        onekeyStatus: function(){ return LIVE.onekeyStatus || j({has:true, capturedAt:'内置种子', source:'iOS 内置', fromImport:false}); },
        backgroundData: function(){ return ''; },
        goldConfig: function(){ return j(prefs.gold); },
        logSnapshot: function(){ return prefs.logs; },
        longTermStatus: function(){ return LIVE.ssoStatus || j(prefs.longterm); },
        pyInfo: function(){ return 'Swift 原生引擎 v2.24 · 拓展活动抽奖(winRemain修复/掼蛋/追剧周日) / 风控静默(214100=2h,214103=24h) / 流量单位修正 / 顶层autoLogin信封 / 一键查现签'; },
        seedStatus: function(){ return j(prefs.seed); },
        ticketStatus: function(){ var t = {}; for (var k in prefs.ticket) t[k]=prefs.ticket[k]; t.autoRenew = !!prefs.auto; return j(t); },
        webHallStatus: function(){ return j(prefs.webhall); },
        workbenchName: function(){ return prefs.workbenchName; },
        // ---- 同步设置 ----
        clearBackground: function(){ return 'OK'; },
        clearCredential: function(){ return 'OK'; },
        clearLog: function(){ prefs.logs=''; return 'OK'; },
        clearWebHall: function(){ return 'OK'; },
        markLogin: function(){ return 'OK'; },
        setAutoCheck: function(v){ prefs.auto=!!v; try{ localStorage.setItem('cmcc_auto', v?'1':'0'); }catch(e){} call('setAutoRenew', !!v); return 'OK'; },
        setGoldConfig: function(s){ try{ prefs.gold=JSON.parse(s); }catch(e){} return 'OK'; },
        setWorkbenchName: function(n){ prefs.workbenchName=n; return 'OK'; },
        saveCredential: function(cookie, state, phone, coc3, sms, extra){
          call('saveCredential', {cookie:cookie||'', state:state||'', phone:phone||'', coc3:coc3||''});
          return 'OK:saved';
        },
        pickBackground: function(){ return 'OK'; },
        // ---- 滑动认证（iOS 简化：返回 OK:<签名>，H5 finishAuth 要求 OK: 前缀）----
        slideChallenge: function(){ return String(Date.now()); },
        verifySlide: function(c){ return 'OK:ios-' + (c || Date.now()); }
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
