//
//  Crypto.swift
//  CmccSignApp iOS — 一键查网关 AES-128-CBC + MD5 签名（CommonCrypto）
//  与 Android 版 cmcc_onekey.py 纯 Python AES 完全等价
//

import Foundation
import CommonCrypto

enum CryptoError: Error {
    case invalidKey, invalidIV, cryptoFailed
}

struct AES128CBC {
    let key: [UInt8]
    let iv: [UInt8]

    init(key: String, iv: String) throws {
        guard let k = key.data(using: .utf8), k.count == 16,
              let v = iv.data(using: .utf8), v.count == 16 else {
            throw CryptoError.invalidKey
        }
        self.key = [UInt8](k)
        self.iv = [UInt8](v)
    }

    func encrypt(_ plain: Data) throws -> Data {
        let inBytes = [UInt8](plain)
        let pad = 16 - (inBytes.count % 16)
        var input = inBytes + [UInt8](repeating: UInt8(pad), count: pad)
        let inCount = input.count
        var out = [UInt8](repeating: 0, count: inCount + 16)
        let outCount = out.count
        var outLen = 0
        // 手动 PKCS7 padding，关闭系统 padding（kCCOption(0)）；
        // count 提前存常量，避免 withUnsafeMutableBytes 闭包内访问 input 触发 exclusivity 冲突
        let status = input.withUnsafeMutableBytes { inBuf in
            out.withUnsafeMutableBytes { outBuf in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES128),
                        CCOptions(0), key, 16, iv,
                        inBuf.baseAddress, inCount,
                        outBuf.baseAddress, outCount, &outLen)
            }
        }
        guard status == kCCSuccess else { throw CryptoError.cryptoFailed }
        return Data(out[0..<outLen])
    }

    func decrypt(_ cipher: Data) throws -> Data {
        let inBytes = [UInt8](cipher)
        guard inBytes.count % 16 == 0, !inBytes.isEmpty else { throw CryptoError.cryptoFailed }
        let inCount = inBytes.count
        var out = [UInt8](repeating: 0, count: inCount)
        let outCount = out.count
        var outLen = 0
        // 用 kCCOptionPKCS7Padding 让 CommonCrypto 自动去 PKCS7；
        // count 提前存常量，避免 withUnsafeMutableBytes 闭包内访问 out 触发 exclusivity 冲突
        let status = out.withUnsafeMutableBytes { outBuf in
            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES128),
                    CCOptions(kCCOptionPKCS7Padding), key, 16, iv,
                    inBytes, inCount,
                    outBuf.baseAddress, outCount, &outLen)
        }
        guard status == kCCSuccess else { throw CryptoError.cryptoFailed }
        return Data(out[0..<outLen])
    }
}

func md5Hex(_ s: String) -> String {
    var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
    if let d = s.data(using: .utf8) {
        _ = d.withUnsafeBytes { buf in
            CC_MD5(buf.baseAddress, CC_LONG(d.count), &digest)
        }
    }
    return digest.map { String(format: "%02x", $0) }.joined()
}
