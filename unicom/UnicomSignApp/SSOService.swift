//
//  SSOService.swift
//  UnicomSignApp — 短信验证码登录（联通官方 App 协议）
//  协议来源：xbwlgzs1/unicom-daily-tasks / canxin121/china-unicom-rs
//

import Foundation

final class SMSLogin {
    static let shared = SMSLogin()

    private static let sendURL = "https://m.client.10010.com/mobileService/sendRadomNum.htm"
    private static let loginURL = "https://m.client.10010.com/mobileService/radomLogin.htm"

    private var ctx: [String: String] = [:]

    /// 供验证页 polyfill 合成 viewStrongValue 用（发验证码时已写入 ctx）
    var mobileForVerify: String { ctx["mobile"] ?? "" }

    /// 固定设备指纹：每次随机生成会被风控判定为新设备并触发腾讯安全验证。
    /// 落本机沙盒，首次生成后不再变化。
    private func deviceId() -> String {
        let conf = SeedService.loadVault()
        if let v = conf["smsDeviceId"] as? String, !v.isEmpty { return v }
        let did = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var patch = conf
        patch["smsDeviceId"] = did
        SeedService.saveVault(patch)
        return did
    }

    private func ua(_ mobile: String) -> String {
        return "Mozilla/5.0 (Linux; Android 13; M2007J3SC Build/TKQ1.220829.002; wv) " +
            "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/107.0.5304.141 " +
            "Mobile Safari/537.36; unicom{version:android@11.0800,desmobile:\(mobile)};" +
            "devicetype{deviceBrand:Xiaomi,deviceModel:M2007J3SC};{yw_code:}"
    }

    private func headers(_ mobile: String) -> [String: String] {
        return [
            "User-Agent": ua(mobile),
            "Content-Type": "application/x-www-form-urlencoded",
            "X-Requested-With": "com.sinovatech.unicom.ui",
            "Accept": "*/*",
            "Origin": "https://img.client.10010.com",
            "Referer": "https://img.client.10010.com/"
        ]
    }

    private func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    /// 第一步：发送短信验证码。触发安全验证时返回 captcha 提示与验证 URL。
    /// resultToken 是完成腾讯安全验证后回调 URL 中的 token，填入即可过风控。
    func sendSMS(mobile: String, resultToken: String = "") -> [String: Any] {
        let m = mobile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard m.count == 11, m.allSatisfy({ $0.isNumber }) else {
            return ["ok": false, "msg": "手机号必须是 11 位数字"]
        }
        let appId = UCrypto.appId()
        let did = deviceId()
        ctx = ["mobile": m, "appId": appId, "deviceId": did]

        guard let encMobile = UCrypto.rsaEncrypt(m) else {
            return ["ok": false, "msg": "RSA 加密失败"]
        }
        // 固定 androidId 对齐生产脚本；resultToken 来自安全验证回调
        let form: [String: String] = [
            "isFirstInstall": "1",
            "simCount": "1",
            "yw_code": "",
            "deviceOS": "android13",
            "mobile": encMobile,
            "netWay": "Wifi",
            "loginCodeLen": "6",
            "deviceId": did,
            "deviceCode": did,
            "version": "android@11.0800",
            "send_flag": resultToken.isEmpty ? "" : "1",
            "resultToken": resultToken,
            "keyVersion": "",
            "provinceChanel": "general",
            "appId": appId,
            "deviceModel": "M2007J3SC",
            "androidId": "291a7deb1d716b5a",
            "deviceBrand": "Xiaomi",
            "timestamp": timestamp()
        ]
        let r = UnicomSession.shared.request("POST", Self.sendURL,
                                             form: form, headers: headers(m))
        guard let j = r.json as? [String: Any] else {
            return ["ok": false, "msg": "非 JSON 响应 HTTP\(r.status)：\(r.body.prefix(120))"]
        }
        let code = "\(j["code"] ?? "")"
        let rsp = "\(j["rsp_code"] ?? "")"
        let msg = "\(j["dsc"] ?? j["msg"] ?? j["rsp_desc"] ?? "")"
        if ["0", "0000"].contains(code) || ["0", "0000"].contains(rsp)
            || msg.contains("验证码已发送") || msg.contains("发送成功") {
            return ["ok": true, "msg": msg.isEmpty ? "验证码已发送" : msg]
        }
        if ["ECS99998", "ECS99999"].contains(code) || ["ECS99998", "ECS99999"].contains(rsp)
            || msg.contains("图形验证码") || msg.contains("安全验证") || msg.contains("风控") {
            let verify = "\(j["url"] ?? "")"
            return ["ok": false, "captcha": true,
                    "msg": "触发安全验证：打开验证页完成后，把回调 URL 里的 resultToken 填进登录框再发送",
                    "url": verify.isEmpty ? "https://img.client.10010.com/loginRisk/index.html" : verify]
        }
        return ["ok": false, "msg": "[\(code.isEmpty ? rsp : code)] \(msg)"]
    }

    /// 第二步：短信码登录，成功即写凭证。
    func login(code smsCode: String) -> [String: Any] {
        let code = smsCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = ctx["mobile"], let appId = ctx["appId"], let did = ctx["deviceId"] else {
            return ["ok": false, "msg": "请先点发送验证码"]
        }
        guard code.count >= 4 && code.count <= 8 && code.allSatisfy({ $0.isNumber }) else {
            return ["ok": false, "msg": "验证码格式错误"]
        }
        guard let encMobile = UCrypto.rsaEncrypt(m), let encPwd = UCrypto.rsaEncrypt(code) else {
            return ["ok": false, "msg": "RSA 加密失败"]
        }
        let form: [String: String] = [
            "isFirstInstall": "1",
            "simCount": "1",
            "yw_code": "",
            "loginStyle": "0",
            "isRemberPwd": "true",
            "deviceOS": "android13",
            "mobile": encMobile,
            "netWay": "Wifi",
            "version": "android@11.0800",
            "deviceId": did,
            "password": encPwd,
            "keyVersion": "",
            "provinceChanel": "general",
            "appId": appId,
            "deviceModel": "M2007J3SC",
            "androidId": "291a7deb1d716b5a",
            "deviceBrand": "Xiaomi",
            "timestamp": timestamp()
        ]
        let r = UnicomSession.shared.request("POST", Self.loginURL,
                                             form: form, headers: headers(m))
        guard let j = r.json as? [String: Any] else {
            return ["ok": false, "msg": "非 JSON 响应 HTTP\(r.status)：\(r.body.prefix(120))"]
        }
        let token = "\(j["token_online"] ?? "")"
        if token.isEmpty || token == "null" {
            return ["ok": false,
                    "msg": "登录失败 [\(j["code"] ?? j["rsp_code"] ?? "?")] \(j["dsc"] ?? j["msg"] ?? "无 token_online")"]
        }
        var ck = ""
        if let v = j["JUT"] as? String, !v.isEmpty { ck += "JUT=\(v)" }
        for key in ["ecs_token", "ecs_acc"] {
            if let v = j[key] as? String, !v.isEmpty {
                ck += (ck.isEmpty ? "" : "; ") + "\(key)=\(v)"
            }
        }
        UnicomSession.shared.setCredential(
            token: token,
            appId: "\(j["appId"] ?? appId)",
            mobile: m,
            cookie: ck
        )
        return ["ok": true, "msg": "短信登录成功，凭证已保存到本机"]
    }
}
