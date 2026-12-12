// 逻辑测试入口（CI: swiftc QMCrypto.swift QMService.swift QMShim.swift main.swift）
// 仅覆盖纯 Foundation 逻辑：签名/参数排序/任务判定/cookie 解析/脱敏。
import Foundation

var pass = 0, fail = 0
func ck(_ name: String, _ cond: Bool) {
    if cond { pass += 1; print("PASS \(name)") }
    else { fail += 1; print("FAIL \(name)") }
}

// MD5 向量
ck("md5abc", QMCrypto.md5("abc") == "900150983cd24fb0d6963f7d28e17f72")
ck("md5empty", QMCrypto.md5("") == "d41d8cd98f00b204e9800998ecf8427e")
// 参数排序（跳过 sign 与空值）
ck("join sort", QMCrypto.joinParams(["b":"2","a":"1","sign":"x","e":""]) == "a=1&b=2")
// 脱敏
ck("mask uid", QMCrypto.maskUID("12345678901") == "123****8901")
ck("mask bad", QMCrypto.maskUID("abc") == "***")

// cookie 解析
let svc = QMService()
let cookie = "uin=o123456789;qm_keystone=abc123; qqmusic_key=xyz"
ck("cookie uin", svc.cookieValue(cookie, "uin") == "o123456789")
ck("cookie missing", svc.cookieValue(cookie, "nope") == nil)
ck("extract uin", svc.extractUIN(from: cookie) == "o123456789")

// 任务完成判定（服务端 Progress 为准）
func done(_ p: Int, _ target: Int, _ maxT: Int) -> Bool { p >= max(1, target > 0 ? target : maxT) }
ck("task done", done(3,3,1))
ck("task undone", !done(2,3,1))
ck("task maxtimes", done(2,0,2))

// 注入脚本存在
ck("shim has qm", QMShim.source.contains("window.__qm"))
ck("shim has labels", QMShim.source.contains("看视频领金币"))
ck("shim has fallback", QMShim.source.contains("fallbackTextAd"))

print("TOTAL pass=\(pass) fail=\(fail)")
exit(fail == 0 ? 0 : 1)
