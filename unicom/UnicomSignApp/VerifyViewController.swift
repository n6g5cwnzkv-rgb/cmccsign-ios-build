//
//  VerifyViewController.swift
//  UnicomSignApp — 内嵌安全验证页（联通风控滑块）
//
//  用系统 Safari 打开风控页会因 UA / Referer 不匹配而白屏。
//  本页用联通 App UA 在 App 内加载，自动从回调 URL 抓取 resultToken 回填。
//

import UIKit
import WebKit

final class VerifyViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {

    private let web: WKWebView
    private let initialURL: URL
    private let hint = UILabel()
    var onToken: ((String, String) -> Void)?

    private static let ua = "Mozilla/5.0 (Linux; Android 13; M2007J3SC Build/TKQ1.220829.002; wv) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/107.0.5304.141 " +
        "Mobile Safari/537.36; unicom{version:android@11.0800,desmobile:};" +
        "devicetype{deviceBrand:Xiaomi,deviceModel:M2007J3SC};{yw_code:}"

    init(url: URL) {
        initialURL = url
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        web = WKWebView(frame: .zero, configuration: cfg)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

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

        hint.text = "完成滑块后会自动回填 resultToken；若停在空白页，点「复制当前链接」粘回登录框也可自动解析。"
        hint.textColor = UIColor(hex: "#94A3B8")
        hint.font = .systemFont(ofSize: 11)
        hint.numberOfLines = 2
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)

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

            web.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 4),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        web.load(URLRequest(url: initialURL))
    }

    @objc private func closePage() { dismiss(animated: true) }
    @objc private func reloadPage() { web.reload() }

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
    }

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
