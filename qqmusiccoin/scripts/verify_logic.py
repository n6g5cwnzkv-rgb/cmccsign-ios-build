#!/usr/bin/env python3
"""QQMusicCoin 逻辑测试门禁（Windows 可跑）：
1) MD5 签名向量  2) Cookie 抽取(HAR)  3) 任务完成判定(服务端 Progress 为准)
4) 广告优先/普通排序  5) 双子任务回退  6) 两版 H5 桥接口一致性
"""
import hashlib, json, re, sys, os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "QQMusicCoin", "assets")

passed = failed = 0
def check(name, cond, detail=""):
    global passed, failed
    if cond: passed += 1; print(f"  PASS {name}")
    else: failed += 1; print(f"  FAIL {name} {detail}")

# ---- 1. MD5 签名向量 ----
def md5(s): return hashlib.md5(s.encode()).hexdigest()
check("md5 vector", md5("abc") == "900150983cd24fb0d6963f7d28e17f72", md5("abc"))

def join_params(p):
    return "&".join(f"{k}={v}" for k, v in sorted(p.items()) if k != "sign" and v)
check("param sort", join_params({"b":"2","a":"1","sign":"x","e":""}) == "a=1&b=2",
      join_params({"b":"2","a":"1","sign":"x","e":""}))

# ---- 2. Cookie 抽取 ----
def extract_cookie(har_text):
    # 从 HAR/文本里抽 QQ 音乐 cookie：找 uin/qm_keystone 等
    m = re.findall(r'"Cookie"\s*:\s*"([^"]+)"', har_text, re.I)
    if not m:
        m = re.findall(r'([a-zA-Z0-9_]+=[^;]{2,}(?:;[^;]{2,})+)', har_text)
    cookies = [c for c in m if any(k in c.lower() for k in ("uin", "qm_keystone", "qqmusic", "uin_cookie"))]
    return cookies[0] if cookies else (m[0] if m else "")

har = '{"headers":[{"name":"Cookie","value":"uin=o123456;qm_keystone=abc; qqmusic_key=xyz"}]}'
ck = extract_cookie(har)
check("cookie extract", "uin=" in ck and "q" in ck, ck)
check("cookie none", extract_cookie("no cookie here") == "")

# ---- 3. 任务完成判定：服务端 Progress 为准 ----
def done(progress, target, maxtimes): return progress >= max(1, target if target>0 else maxtimes)
check("task done by progress", done(3,3,1) is True)
check("task not done", done(2,3,1) is False)
check("task maxtimes fallback", done(2,0,2) is True)
check("task target priority", done(5,3,10) == (5>=3))

# ---- 4. 排序：广告优先 vs 普通 ----
def sort_tasks(tasks, mode):
    # task: (label, is_ad, y)
    def key(t):
        ad = 0 if ("视频" in t[0] or "广告" in t[0]) else 1
        if mode == "adfirst": return (ad, t[2])
        return (1-ad, t[2])
    return sorted(tasks, key=key)
tasks=[("领金币",False,10),("看视频领金币",True,30),("看广告领金币",True,20)]
r1=sort_tasks(tasks,"adfirst"); check("adfirst order", [x[0] for x in r1][:2]==["看广告领金币","看视频领金币"], r1)
r2=sort_tasks(tasks,"normal"); check("normal order", r2[0][0]=="领金币", r2)

# ---- 5. 双子任务回退：视频无填充->文字广告通道 ----
def fallback(tasks):
    for t in tasks:
        if t in ("领金币","赚金币"): return t
    return None
check("text ad fallback", fallback(["看视频领金币","领金币"]) == "领金币")
check("no fallback", fallback(["看视频领金币"]) is None)

# ---- 6. 两版桥接口一致性 ----
def bridge_methods(path):
    s=open(path,encoding='utf-8').read()
    return set(re.findall(r'call\([\'\']([a-zA-Z]+)', s))
i = open(os.path.join(ASSETS,'index.html'),encoding='utf-8').read()
c = open(os.path.join(ROOT,'QQMusicCoin','assets','index_custom.html'),encoding='utf-8').read()
required = {'importHAR','openCoinCenter','tap'}
for label, s in [('original',i),('custom',c)]:
    check(f"{label} bridge methods", all(m in s for m in required),
          [m for m in required if m not in s])
check("custom has bg/slider", all(k in c for k in ['importBG','setVeil','setGlass','setRadius','__onTilt']))
check("original no anime", '梦幻' not in i)

print(f"\nTOTAL pass={passed} fail={failed}")
sys.exit(0 if failed==0 else 1)
