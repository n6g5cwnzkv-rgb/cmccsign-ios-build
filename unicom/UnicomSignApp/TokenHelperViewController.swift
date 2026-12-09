//
//  TokenHelperViewController.swift
//  UnicomSignApp — 内嵌联通 Token 在线助手（短信版）
//
//  用户在页面里完成短信登录，助手返回
//  手机号#验证码#token_online#ecs_token#appid
//  本页抓取后回调原生：存凭证 -> onLine.htm 换取 ecs_token -> 一键查可用。
//

import UIKit
import WebKit

final class TokenHelperViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler, UITextFieldDelegate {

    static let helperURL = "http://106.53.60.84:5678/"
    private static let bridgeName = "tokenHelper"

    private lazy var web: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let cc = WKUserContentController()
        cc.add(self, name: Self.bridgeName)
        cc.addUserScript(WKUserScript(source: Self.watchJS,
                                      injectionTime: .atDocumentEnd,
                                      forMainFrameOnly: true))
        cfg.userContentController = cc
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = self
        w.backgroundColor = .white
        w.translatesAutoresizingMaskIntoConstraints = false
        return w
    }()

    private let bar = UIView()
    private let titleLabel = UILabel()
    private let closeBtn = UIButton(type: .system)
    private let reloadBtn = UIButton(type: .system)
    private let hint = UILabel()
    private let manualField = UITextField()
    private let manualBtn = UIButton(type: .system)

    /// token_online, appId, mobile, ecsToken
    var onCredential: ((String, String, String, String) -> Void)?
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "#050A1E")
        buildUI()
        if let u = URL(string: Self.helperURL) {
            web.load(URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        }
    }

    private func buildUI() {
        bar.backgroundColor = UIColor(hex: "#0B1330")
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        titleLabel.text = "联通凭证助手"
        titleLabel.textColor = .white
        titleLabel.font = .boldSystemFont(ofSize: 16)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(titleLabel)

        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.setTitleColor(UIColor(hex: "#7DD3FC"), for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        closeBtn.addTarget(self, action: #selector(closePage), for: .touchUpInside)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(closeBtn)

        reloadBtn.setTitle("刷新", for: .normal)
        reloadBtn.setTitleColor(UIColor(hex: "#7DD3FC"), for: .normal)
        reloadBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        reloadBtn.addTarget(self, action: #selector(reloadPage), for: .touchUpInside)
        reloadBtn.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(reloadBtn)

        hint.text = "填手机号 → 发送验证码 → 填验证码 → 立即登录。成功后凭证自动回填，无需手动复制。"
        hint.textColor = UIColor(hex: "#94A3B8")
        hint.font = .systemFont(ofSize: 11)
        hint.numberOfLines = 2
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)

        manualField.placeholder = "手动回填：token_online#appid（或完整 5 段）"
        manualField.textColor = .white
        manualField.attributedPlaceholder = NSAttributedString(
            string: "手动回填：token_online#appid（或完整 5 段）",
            attributes: [.foregroundColor: UIColor(hex: "#64748B")])
        manualField.backgroundColor = UIColor(hex: "#111B3A")
        manualField.layer.cornerRadius = 6
        manualField.layer.borderWidth = 1
        manualField.layer.borderColor = UIColor(hex: "#334155").cgColor
        manualField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        manualField.leftViewMode = .always
        manualField.autocapitalizationType = .none
        manualField.autocorrectionType = .no
        manualField.returnKeyType = .done
        manualField.delegate = self
        manualField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(manualField)

        manualBtn.setTitle("回填", for: .normal)
        manualBtn.setTitleColor(.white, for: .normal)
        manualBtn.backgroundColor = UIColor(hex: "#2563EB")
        manualBtn.layer.cornerRadius = 6
        manualBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        manualBtn.addTarget(self, action: #selector(manualSubmit), for: .touchUpInside)
        manualBtn.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(manualBtn)

        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 44),

            titleLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            closeBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            reloadBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -14),
            reloadBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            hint.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            hint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            manualField.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 4),
            manualField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            manualField.heightAnchor.constraint(equalToConstant: 34),

            manualBtn.centerYAnchor.constraint(equalTo: manualField.centerYAnchor),
            manualBtn.leadingAnchor.constraint(equalTo: manualField.trailingAnchor, constant: 8),
            manualBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            manualBtn.widthAnchor.constraint(equalToConstant: 60),
            manualBtn.heightAnchor.constraint(equalToConstant: 34),

            web.topAnchor.constraint(equalTo: manualField.bottomAnchor, constant: 4),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    // MARK: - 原生桥

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == Self.bridgeName,
              let body = message.body as? [String: Any] else { return }
        deliver(token: "\(body["token"] ?? "")",
                appId: "\(body["appId"] ?? "")",
                mobile: "\(body["mobile"] ?? "")",
                ecs: "\(body["ecsToken"] ?? "")")
    }

    private func deliver(token: String, appId: String, mobile: String, ecs: String) {
        guard !delivered, !token.isEmpty else { return }
        delivered = true
        onCredential?(token, appId, mobile, ecs)
        DispatchQueue.main.async { [weak self] in
            self?.dismiss(animated: true)
        }
    }

    // MARK: - 手动回填

    @objc private func closePage() { dismiss(animated: true) }
    @objc private func reloadPage() { web.reload() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        manualSubmit()
        return true
    }

    @objc private func manualSubmit() {
        view.endEditing(true)
        let s = (manualField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if let c = Self.parse(s) {
            deliver(token: c.0, appId: c.1, mobile: c.2, ecs: c.3)
        } else {
            hint.text = "未识别，格式应为 token_online#appid 或 手机号#验证码#token_online#ecs_token#appid"
        }
    }

    /// 解析助手输出：完整 5 段或简化 2 段
    static func parse(_ raw: String) -> (String, String, String, String)? {
        let p = raw.split(separator: "#").map { String($0).trimmingCharacters(in: .whitespaces) }
        if p.count >= 5 {
            let token = p[2], appId = p[4], mobile = p[0], ecs = p[3]
            if !token.isEmpty, !appId.isEmpty { return (token, appId, mobile, ecs) }
        }
        if p.count >= 2 {
            let token = p[0], appId = p[1]
            if token.count >= 8, !appId.isEmpty { return (token, appId, "", "") }
        }
        return nil
    }

    // MARK: - 抓取脚本

    private static let watchJS: String = """
    (function(){
      if (window.__ucHelperWatch) return;
      window.__ucHelperWatch = true;
      function grab(){
        var raw = '';
        var a = document.querySelector('#res-raw');
        var b = document.querySelector('#res-simple-raw');
        var ph = document.querySelector('#ph');
        if (a && a.value && a.value.indexOf('#') > 0) raw = a.value;
        if (!raw && b && b.value && b.value.indexOf('#') > 0) raw = b.value;
        if (!raw) return null;
        var p = raw.split('#');
        var token='', appid='', mobile='', ecs='';
        if (p.length >= 5) { mobile=p[0]; token=p[2]; ecs=p[3]; appid=p[4]; }
        else if (p.length >= 2) { token=p[0]; appid=p[1]; if (ph && ph.value) mobile=ph.value; }
        token=(token||'').trim(); appid=(appid||'').trim();
        if (token.length < 8 || !appid) return null;
        return {token:token, appId:appid, mobile:mobile, ecsToken:ecs, raw:raw};
      }
      var timer = setInterval(function(){
        var d = grab();
        if (!d) return;
        clearInterval(timer);
        try { window.webkit.messageHandlers.tokenHelper.postMessage(d); } catch(e){}
      }, 600);
      setTimeout(function(){ clearInterval(timer); }, 15*60*1000);
    })();
    """

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 createWebViewWithConfiguration configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url { webView.load(URLRequest(url: u)) }
        return nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        hint.text = "助手页加载失败：\(error.localizedDescription)。可刷新，或用下方手动回填。"
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        hint.text = "助手页加载失败：\(error.localizedDescription)。检查网络或用下方手动回填。"
    }
}
