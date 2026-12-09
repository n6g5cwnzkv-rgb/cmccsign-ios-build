//
//  VerifyViewController.swift
//  UnicomSignApp — 内嵌安全验证页（联通风控滑块）
//
//  用系统 Safari 打开风控页会因 UA / Referer 不匹配而白屏。
//  本页用联通 App UA 在 App 内加载，自动从回调 URL 抓取 resultToken 回填。
//

import UIKit
import WebKit

final class VerifyViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UITextFieldDelegate {

    private lazy var web: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let cc = WKUserContentController()
        cc.add(self, name: Self.bridgeName)
        cc.addUserScript(WKUserScript(source: self.bridgePolyfill,
                                      injectionTime: .atDocumentStart,
                                      forMainFrameOnly: false))
        cfg.userContentController = cc
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.customUserAgent = Self.ua
        w.backgroundColor = .white
        w.translatesAutoresizingMaskIntoConstraints = false
        return w
    }()
    private let initialURL: URL
    private let hint = UILabel()
    private let tokenField = UITextField()
    private let submitBtn = UIButton(type: .system)
    var onToken: ((String, String) -> Void)?
    var mobile: String = ""
    private static let bridgeName = "unicomVerify"

    private static let ua = "Mozilla/5.0 (Linux; Android 13; M2007J3SC Build/TKQ1.220829.002; wv) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/107.0.5304.141 " +
        "Mobile Safari/537.36; unicom{version:android@11.0800,desmobile:};" +
        "devicetype{deviceBrand:Xiaomi,deviceModel:M2007J3SC};{yw_code:}"

    init(url: URL) {
        initialURL = url
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == Self.bridgeName,
              let body = message.body as? [String: Any],
              let token = body["token"] as? String, !token.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onToken?(token, body["url"] as? String ?? "")
            self?.dismiss(animated: true)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    /// 联通风控页依赖原生 JSBridge 才能挂载 Vue。用 JS 模拟 iOS/Android 两侧通道，
    /// 并为 navigateParams 合成 viewStrongValue 让页面进入验证步骤而非 loginError。
    private var bridgePolyfill: String {
      let phone = mobile
      return """
    // 会话补齐：从 URL 取 resultToken / mobile，主动初始化加密头
    (function(){
      function q(n){var m=new RegExp('[?&]'+n+'=([^&]+)').exec(location.href);return m?decodeURIComponent(m[1]):'';}
      var rt=q('resultToken')||q('result_token')||q('ticket')||'';
      var mob=q('mobile')||'';
      if(rt) window.__ucUrlToken=rt;
      if(mob && mob.length===11) window.__ucUrlMobile=mob;
      var crypto=null,busy=false,storeDone=false;
      var oopen=XMLHttpRequest.prototype.open,
          osend=XMLHttpRequest.prototype.send,
          ohead=XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.open=function(m,u){this.__ucUrl=String(u||'');return oopen.apply(this,arguments)};
      XMLHttpRequest.prototype.setRequestHeader=function(k,v){
        if((k==='encrypt-key'||k==='scene-key')&&(!v||v==='')&&crypto){
          v=(k==='encrypt-key')?(crypto.paramKey||''):(crypto.scene||'');
        }
        return ohead.call(this,k,v);
      };
      XMLHttpRequest.prototype.send=function(b){
        var self=this;
        if((this.__ucUrl||'').indexOf('chartCaptcha')>=0 && !crypto && !window.__ucCryptoWait){
          window.__ucCryptoWait=true;
          setTimeout(function(){window.__ucCryptoWait=false;osend.call(self,b);},1500);
          return;
        }
        return osend.apply(this,arguments);
      };
      var timer=setInterval(function(){
        var app=document.querySelector('#app'),vm=app&&app.__vue__;
        var p=vm&&Object.getPrototypeOf(vm.$root);
        if(!p) return;
        if(p.JSEncrypt&&!p.JSEncryptData&&!busy){
          busy=true;
          try{
            p.JSEncrypt({scene:'login',url:'/v1/safeInfo/getKey'})
             .then(function(d){p.JSEncryptData=d;crypto=d;})
             .catch(function(){})
             .finally(function(){busy=false;});
          }catch(e){busy=false;}
        }
        if(p.JSEncryptData) crypto=p.JSEncryptData;
        if(vm&&vm.$store&&window.__ucUrlToken&&!storeDone){
          storeDone=true;
          try{vm.$store.commit('amend',{resultToken:window.__ucUrlToken});}catch(e){}
        }
      },60);
      setTimeout(function(){clearInterval(timer);},20000);
    })();
    (function(){
      var PHONE = "\(phone)";
      function enc(obj){
        try { return btoa(unescape(encodeURIComponent(JSON.stringify(obj)))); }
        catch(e){ return ''; }
      }
      // 合成 viewStrongValue：type=1 短信滑块验证路径
      function maskPhone(p){
        if (!p || p.length < 11) return '';
        return p.substring(0,3) + '****' + p.substring(7);
      }
      function viewStrong(){
        return {
          type:"1",
          mobile: PHONE,
          curNum: maskPhone(PHONE),
          num: maskPhone(PHONE),
          checkUUid:'',
          mainDesc:'为确保是您本人操作，请完成安全验证',
          secDesc:'请使用短信验证码完成验证',
          userType:'01',
          riskState:'0',
          resultToken: window.__ucUrlToken || ''
        };
      }
      function actionData(action){
        if (action === 'navigateParams' || action === 'navigateBackParams') {
          return {viewStrongValue: viewStrong()};
        }
        if (action === 'isLogin' || action === 'isLoginSync') return true;
        if (action === 'appVersion') return '11.0800';
        if (action === 'getSystemInfo') return {status:'0', model:'M2007J3SC', brand:'Xiaomi', osVersion:'13', appVersion:'11.0800'};
        if (action === 'getClientInfo') return {status:'0', clientType:'android', channel:'general'};
        if (action === 'getUserInfo') return {status:'0', mobile:PHONE, userId:'', userAccount:'', provinceCode:'', ecsToken:''};
        return {status:'0'};
      }
      // iOS 同步桥
      var nativePrompt = window.prompt;
      window.prompt = function(msg, def){
        if (def === 'MsJSBridge' || (msg && msg.indexOf('MsJSBridge') > -1)) {
          var action = '';
          try { action = JSON.parse(msg).action || ''; } catch(e) {}
          return enc({data: actionData(action)});
        }
        return nativePrompt ? nativePrompt.apply(window, arguments) : '';
      };
      // Android 同步桥
      window.AndroidMsJSBridge = {
        execSync: function(s){
          var a = null; try { a = JSON.parse(s); } catch(e) {}
          return enc({data: actionData(a && a.action || '')});
        },
        exec: function(s){
          var a = null; try { a = JSON.parse(s); } catch(e) {}
          if (!a || !a.callbackId) return;
          var out = enc({
            callbackId: a.callbackId,
            parameter: {status:'success', data: actionData(a.action)},
            isKeepAlive: false
          });
          setTimeout(function(){
            if (window.MsJSBridge && window.MsJSBridge.callbackFromNative) {
              window.MsJSBridge.callbackFromNative(out);
            } else {
              window.dispatchEvent(new MessageEvent('message', {
                data: {type:'MessageFromNative', message: out}
              }));
            }
          }, 30);
        }
      };
      window.webkit = window.webkit || {};
      window.webkit.messageHandlers = window.webkit.messageHandlers || {};
      if (!window.webkit.messageHandlers.MsJSBridge) {
        window.webkit.messageHandlers.MsJSBridge = {
          postMessage: function(msg){
            var a = null; try { a = JSON.parse(msg); } catch(e) {}
            if (!a || !a.callbackId) return;
            // 验证完成：把 resultToken 回传原生
            if (a.action === 'loginResultToken' && a.parameter && a.parameter.resultToken) {
              try {
                window.webkit.messageHandlers.unicomVerify.postMessage({
                  token: a.parameter.resultToken, url: location.href
                });
              } catch(e){}
            }
            var out = enc({
              callbackId: a.callbackId,
              parameter: {status:'success', data: actionData(a.action)},
              isKeepAlive: false
            });
            setTimeout(function(){
              if (window.MsJSBridge && window.MsJSBridge.callbackFromNative) {
                window.MsJSBridge.callbackFromNative(out);
              }
            }, 30);
          }
        };
      }
    })();
    """
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "#050A1E")

        let bar = UIView()
        bar.backgroundColor = UIColor(hex: "#0B1330")
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        let title = UILabel()
        title.text = "安全验证"
        title.textColor = .white
        title.font = .boldSystemFont(ofSize: 16)
        title.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(title)

        let close = UIButton(type: .system)
        close.setTitle("关闭", for: .normal)
        close.setTitleColor(UIColor(hex: "#7DD3FC"), for: .normal)
        close.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        close.addTarget(self, action: #selector(closePage), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(close)

        let reload = UIButton(type: .system)
        reload.setTitle("刷新", for: .normal)
        reload.setTitleColor(UIColor(hex: "#7DD3FC"), for: .normal)
        reload.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        reload.addTarget(self, action: #selector(reloadPage), for: .touchUpInside)
        reload.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(reload)

        let copy = UIButton(type: .system)
        copy.setTitle("复制当前链接", for: .normal)
        copy.setTitleColor(UIColor(hex: "#7DD3FC"), for: .normal)
        copy.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        copy.addTarget(self, action: #selector(copyLink), for: .touchUpInside)
        copy.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(copy)

        hint.text = "官方图形验证绑定 APP 会话。若显示「系统或网络异常」，请在官方联通 APP 完成验证后复制回调 URL，粘贴下方回填。"
        hint.textColor = UIColor(hex: "#94A3B8")
        hint.font = .systemFont(ofSize: 11)
        hint.numberOfLines = 2
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)

        tokenField.placeholder = "粘贴 resultToken 或完整回调 URL"
        tokenField.textColor = .white
        tokenField.attributedPlaceholder = NSAttributedString(
            string: "粘贴 resultToken 或完整回调 URL",
            attributes: [.foregroundColor: UIColor(hex: "#64748B")])
        tokenField.backgroundColor = UIColor(hex: "#111B3A")
        tokenField.layer.cornerRadius = 6
        tokenField.layer.borderWidth = 1
        tokenField.layer.borderColor = UIColor(hex: "#334155").cgColor
        tokenField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        tokenField.leftViewMode = .always
        tokenField.autocapitalizationType = .none
        tokenField.autocorrectionType = .no
        tokenField.returnKeyType = .done
        tokenField.delegate = self
        tokenField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tokenField)

        submitBtn.setTitle("回填", for: .normal)
        submitBtn.setTitleColor(.white, for: .normal)
        submitBtn.backgroundColor = UIColor(hex: "#2563EB")
        submitBtn.layer.cornerRadius = 6
        submitBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        submitBtn.addTarget(self, action: #selector(submitToken), for: .touchUpInside)
        submitBtn.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(submitBtn)

        web.navigationDelegate = self
        web.uiDelegate = self
        web.customUserAgent = Self.ua
        web.backgroundColor = .white
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 44),

            title.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            title.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            copy.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            copy.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            reload.trailingAnchor.constraint(equalTo: copy.leadingAnchor, constant: -12),
            reload.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: reload.leadingAnchor, constant: -12),
            close.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            hint.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            hint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            tokenField.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 4),
            tokenField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            tokenField.heightAnchor.constraint(equalToConstant: 34),

            submitBtn.centerYAnchor.constraint(equalTo: tokenField.centerYAnchor),
            submitBtn.leadingAnchor.constraint(equalTo: tokenField.trailingAnchor, constant: 8),
            submitBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            submitBtn.widthAnchor.constraint(equalToConstant: 60),
            submitBtn.heightAnchor.constraint(equalToConstant: 34),

            web.topAnchor.constraint(equalTo: tokenField.bottomAnchor, constant: 4),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        web.load(URLRequest(url: initialURL))
    }

    @objc private func closePage() { dismiss(animated: true) }
    @objc private func reloadPage() { web.reload() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitToken()
        return true
    }

    @objc private func submitToken() {
        view.endEditing(true)
        deliverText(tokenField.text ?? "")
    }

    /// 接受完整回调 URL 或纯 resultToken
    private func deliverText(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if let t = Self.extractToken(from: s), !t.isEmpty {
            onToken?(t, s)
            dismiss(animated: true)
            return
        }
        let allowed: Set<Character> = ["a","b","c","d","e","f","g","h","i","j","k","l","m","n","o","p","q","r","s","t","u","v","w","x","y","z",
                                       "A","B","C","D","E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z",
                                       "0","1","2","3","4","5","6","7","8","9",".","_","-","~","%"]
        let token = String(s.filter { allowed.contains($0) })
        if token.count >= 16 {
            onToken?(token, s)
            dismiss(animated: true)
        } else {
            hint.text = "未识别到 resultToken，请粘贴完整回调 URL 或至少 16 位的 token"
        }
    }

    @objc private func copyLink() {
        let u = web.url?.absoluteString ?? initialURL.absoluteString
        UIPasteboard.general.string = u
        hint.text = "链接已复制，也可直接粘回登录框自动解析 token"
        deliver(u)
    }

    private func deliver(_ url: String) {
        guard let token = Self.extractToken(from: url) else { return }
        onToken?(token, url)
        dismiss(animated: true)
    }

    // MARK: - 导航拦截：抓 resultToken

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = navigationAction.request.url?.absoluteString, Self.extractToken(from: u) != nil {
            decisionHandler(.cancel)
            deliver(u)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString { deliver(u) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString { deliver(u) }
        webView.evaluateJavaScript(Self.tokenWatchJS, completionHandler: nil)
        webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] text, _ in
            guard let self = self, let s = text as? String else { return }
            if s.contains("系统或网络异常") || s.contains("验证错误") {
                self.hint.text = "官方图形验证绑定 APP 会话，第三方环境无法完成。请在官方联通 APP 完成验证后复制回调 URL，粘贴下方回填。"
            }
        }
    }

    /// 验证完成后 token 可能落在 location / localStorage / sessionStorage / DOM，
    /// 注入定时器扫描并推送给原生，覆盖「不跳转只写本地」的风控实现。
    private static let tokenWatchJS: String = """
    (function(){
      if (window.__ucTokenWatch) return;
      window.__ucTokenWatch = true;
      var key = /(?:resultToken|result_token|resulttoken|riskToken|verifyToken|validateToken|token|ticket)[=:'"\\s]+([A-Za-z0-9._~%\\-]{16,})/i;
      function find(src){
        if (!src) return '';
        try {
          var m = String(src).match(key);
          if (m) return m[1];
        } catch(e){}
        return '';
      }
      function scan(){
        var t = find(location.href);
        if (!t) {
          try {
            for (var i=0;i<localStorage.length;i++){
              t = find(localStorage.getItem(localStorage.key(i)));
              if (t) break;
            }
          } catch(e){}
        }
        if (!t) {
          try {
            for (var j=0;j<sessionStorage.length;j++){
              t = find(sessionStorage.getItem(sessionStorage.key(j)));
              if (t) break;
            }
          } catch(e){}
        }
        if (!t && document.body) t = find(document.body.innerText);
        if (t && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.unicomVerify) {
          try {
            window.webkit.messageHandlers.unicomVerify.postMessage({token:t, url:location.href});
          } catch(e){}
        }
      }
      var timer = setInterval(scan, 1200);
      setTimeout(function(){ clearInterval(timer); }, 5*60*1000);
      scan();
    })();
    """

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        hint.text = "验证页加载失败：\(error.localizedDescription)。可刷新或点「复制当前链接」。"
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        hint.text = "验证页加载失败：\(error.localizedDescription)。可刷新或点「复制当前链接」。"
    }

    func webView(_ webView: WKWebView,
                 createWebViewWithConfiguration configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url {
            webView.load(URLRequest(url: u))
        }
        return nil
    }

    // MARK: - Token 解析

    static func extractToken(from raw: String) -> String? {
        guard let u = URLComponents(string: raw) else { return nil }
        let keys = ["resultToken", "result_token", "resulttoken",
                    "riskToken", "verifyToken", "validateToken",
                    "ticket", "token"]
        func pick(_ items: [URLQueryItem]?) -> String? {
            guard let items = items else { return nil }
            for k in keys {
                if let v = items.first(where: { $0.name.lowercased() == k.lowercased() })?.value,
                   !v.isEmpty { return v }
            }
            return nil
        }
        if let v = pick(u.queryItems) { return v }
        if let frag = u.fragment {
            let parts = frag.split(separator: "&").compactMap { p -> URLQueryItem? in
                let kv = p.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { return nil }
                return URLQueryItem(name: String(kv[0]), value: String(kv[1]))
            }
            if let v = pick(parts) { return v }
        }
        return nil
    }

    static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = "https://img.client.10010.com/loginRisk/index.html" }
        if s.hasPrefix("//") { s = "https:" + s }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://img.client.10010.com/" + s.replacingOccurrences(of: "^/+", with: "", options: .regularExpression)
        }
        return URL(string: s)
    }
}
