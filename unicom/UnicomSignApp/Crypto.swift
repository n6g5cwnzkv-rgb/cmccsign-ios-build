//
//  Crypto.swift
//  UnicomSignApp — 联通登录 RSA / 积分中心 HMAC-SHA256 / 随机设备标识
//

import Foundation
import Security
import CryptoKit

enum UCrypto {
    // 联通官方 App 内联 RSA 公钥（1024 bit，PKCS#1 v1.5）
    static let rsaPublicB64 = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDc+CZK9bBA9IU+gZUOc6FUGu7y" +
        "O9WpTNB0PzmgFBh96Mg1WrovD1oqZ+eIF4LjvxKXGOdI79JRdve9NPhQo07+uqGQ" +
        "gE4imwNnRx7PFtCRryiIEcUoavuNtuRVoBAm6qdB0SrctgaqGfLgKvZHOnwTjyNq" +
        "jBUxzMeQlEC2czEMSwIDAQAB"

    static func randomDigits(_ n: Int) -> String {
        let pool = Array("0123456789")
        var s = ""
        for _ in 0..<n { s.append(pool.randomElement() ?? "0") }
        return s
    }

    static func randomHex(_ n: Int) -> String {
        let pool = Array("0123456789abcdef")
        var s = ""
        for _ in 0..<n { s.append(pool.randomElement() ?? "0") }
        return s
    }

    static func randomAlnum(_ n: Int) -> String {
        let pool = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var s = ""
        for _ in 0..<n { s.append(pool.randomElement() ?? "0") }
        return s
    }

    /// 联通短信登录：明文 + 6 位随机数字，RSA PKCS1_v1_5，Base64
    static func rsaEncrypt(_ value: String) -> String? {
        let plain = value + randomDigits(6)
        guard let der = Data(base64Encoded: rsaPublicB64),
              let data = plain.data(using: .utf8) else { return nil }
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 1024
        ]
        guard let key = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil)
        else { return nil }
        guard let enc = SecKeyCreateEncryptedData(
            key, .rsaEncryptionPKCS1, data as CFData, nil
        ) else { return nil }
        return (enc as Data).base64EncodedString()
    }

    /// m.jf.10010.com 积分中心：HMAC-SHA256(nonce + ts, secretKey)
    static func hmacSHA256(key: String, message: String) -> String {
        guard let kd = key.data(using: .utf8), let md = message.data(using: .utf8)
        else { return "" }
        let key = SymmetricKey(data: kd)
        let code = HMAC<SHA256>.authenticationCode(for: md, using: key)
        return code.map { String(format: "%02x", $0) }.joined()
    }

    /// 官方 App 登录使用的随机 appId
    static func appId() -> String {
        let d = { randomDigits(1) }
        return "\(d())f\(d())af\(d())\(d())ad\(d())" +
            "912d306b5053abf90c7ebbb695887bc" +
            "870ae0706d573c348539c26c5c0a878641fcc0d3e90acb9be1e6ef858a" +
            "59af546f3c826988332376b7d18c8ea2398ee3a9c3db947e2471d32a49612"
    }

    static func firstMatch(_ pattern: String, in text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []),
              let m = re.firstMatch(in: text, options: [],
                                    range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text)
        else { return "" }
        return String(text[r])
    }
}
