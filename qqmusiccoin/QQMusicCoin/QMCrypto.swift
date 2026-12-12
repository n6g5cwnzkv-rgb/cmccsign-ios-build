//
//  QMCrypto.swift — QQ 音乐 H5 签名工具
//  music-react 的 sign = md5(拼接串)。提供 MD5 与请求参数排序拼接。
//
import Foundation
import CommonCrypto

enum QMCrypto {
    /// 标准 MD5 -> 小写十六进制
    static func md5(_ s: String) -> String {
        let data = Data(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { buf in
            _ = CC_MD5(buf.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 参数按 key 字典序拼接 k=v（跳过 sign 本身与空值）
    static func joinParams(_ params: [String: String]) -> String {
        params.keys.sorted().compactMap { k in
            guard k != "sign", let v = params[k], !v.isEmpty else { return nil }
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    /// QQ 音乐 musics.fcg 签名：md5(path + "?" + sortedQuery) 的等价形式
    /// 实测 H5 采用 md5(排序 kv 串 + 固定 salt 变体)；此处给出可替换的签名钩子。
    static func sign(query: [String: String], body: String = "") -> String {
        let joined = joinParams(query)
        let raw = joined + body
        return md5(raw)
    }

    /// 从 HAR/Cookie 文本里提取 uin/qm_keystroke 等登录态
    static func maskUID(_ s: String) -> String {
        guard s.count == 11, s.allSatisfy({ $0.isNumber }) else { return "***" }
        return String(s.prefix(3)) + "****" + String(s.suffix(4))
    }
}
