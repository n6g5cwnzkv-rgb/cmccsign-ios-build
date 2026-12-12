//
//  QMService.swift — QQ 音乐金币中心：抓包导入 / Cookie 注入 / CGI 直连(备用) / 任务状态模型
//
import Foundation

final class QMService {
    static let shared = QMService()

    /// 金币中心 H5（官方，自带签名/广告 SDK）
    static let coinCenterURL = "https://i2.y.qq.com/n3/coin_center/pages/client_v1/index.html?_hidehd=1&_hdct=2&_miniplayer=1&ADTAG=mytab1"
    static let cgiBase = "https://u6.y.qq.com/cgi-bin/musics.fcg"

    /// 从导入的抓包文本（HAR / Cookie 头 / 原始文本）里提取 cookie
    func extractCookie(from text: String) -> String {
        var result = ""
        // 1) HAR 里的 "Cookie: xxx" 或 "cookie": "xxx"
        let patterns = [
            #"(?i)"?cookie"?\s*[:=]\s*"([^"]{20,})""#,
            #"(?i)cookie\s*:\s*([^\r\n]{20,})"#,
            #"(?i)set-cookie\s*:\s*([^\r\n]{20,})"#
        ]
        for p in patterns {
            if let m = regexFirst(text, p) { result = m; break }
        }
        if result.isEmpty {
            // 2) 直接就是 k=v;k=v 形式
            if text.contains("=") && text.contains(";") && text.count < 8000 {
                result = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return cleanCookie(result)
    }

    /// 提取 uin（脱敏展示用）
    func extractUIN(from cookie: String) -> String {
        for key in ["uin", "qqmusic_uin", "musicid", "music_id", "uid"] {
            if let v = cookieValue(cookie, key), !v.isEmpty { return v }
        }
        return ""
    }

    func cookieValue(_ cookie: String, _ key: String) -> String? {
        for part in cookie.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces) == key {
                return String(kv[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func cleanCookie(_ s: String) -> String {
        var x = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if x.hasPrefix("\"") && x.hasSuffix("\"") { x = String(x.dropFirst().dropLast()) }
        x = x.replacingOccurrences(of: "\\\"", with: "\"")
        x = x.replacingOccurrences(of: "\\n", with: "")
        return x
    }

    private func regexFirst(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = s as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let m = re.firstMatch(in: s, options: [], range: range), m.numberOfRanges >= 2 else { return nil }
        let r = m.range(at: 1)
        guard r.location != NSNotFound else { return nil }
        return ns.substring(with: r)
    }

    /// CGI 直连（备用通道）：module/method/param -> musics.fcg
    /// 主通道走 H5 自带签名；此通道供签名已就绪时直调。
    func callCGI(module: String = "music.activeCenter.ActTaskNewSvr",
                 method: String,
                 param: [String: Any],
                 cookie: String,
                 sign: String,
                 completion: @escaping (Result<[String: Any], Error>) -> Void) {
        let bodyObj: [[String: Any]] = [["module": module, "method": method, "param": param]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj, options: []),
              let bodyStr = String(data: bodyData, encoding: .utf8) else {
            completion(.failure(NSError(domain: "QM", code: -1, userInfo: [NSLocalizedDescriptionKey: "body 序列化失败"])))
            return
        }
        var comps = URLComponents(string: Self.cgiBase)!
        comps.queryItems = [
            URLQueryItem(name: "platform", value: "h5"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "inCharset", value: "utf-8"),
            URLQueryItem(name: "outCharset", value: "utf-8"),
            URLQueryItem(name: "notice", value: "0"),
            URLQueryItem(name: "needNewCode", value: "1"),
            URLQueryItem(name: "sign", value: sign),
            URLQueryItem(name: "_webcgikey", value: "\(module)_\(method)")
        ]
        guard let url = comps.url else { completion(.failure(NSError(domain: "QM", code: -2, userInfo: nil))); return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.httpBody = Data(("data=" + bodyStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!).utf8)
        URLSession.shared.dataTask(with: req) { data, _, err in
            if let err = err { completion(.failure(err)); return }
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(.failure(NSError(domain: "QM", code: -3, userInfo: [NSLocalizedDescriptionKey: "响应解析失败"])))
                return
            }
            completion(.success(json))
        }.resume()
    }
}

/// 任务模型（服务端 Progress 为准）
struct QMTask {
    let id: String
    let actID: String
    var state: Int
    var progress: Int
    let type: Int
    let maxTimes: Int
    let targetNum: Int64
    let awardTime: Int64
    var isAd: Bool { type == 1003 }
    var done: Bool { progress >= max(1, targetNum > 0 ? Int(targetNum) : maxTimes) }
}
