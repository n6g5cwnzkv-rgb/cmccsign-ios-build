# CmccSignApp iOS —— GitHub Actions 自动打包 IPA

> Windows 无法直接编译 iOS。本仓库配好了 **GitHub Actions macOS 运行器**：把代码 push 到 GitHub，云端自动 `xcodebuild` 编译并产出 IPA，下载后自签安装。全程不需要 Mac。

## 一、三种打包方式（按推荐顺序）

### 方式 A：GitHub Actions + 证书 Secrets → 直接出 signed IPA ✅ 推荐

1. 把本仓库整个目录 push 到你的 GitHub 仓库（main 或 master 分支）。
2. 仓库 → **Settings → Secrets and variables → Actions → New repository secret**，添加：

   | Secret 名 | 值 |
   |---|---|
   | `IOS_P12_BASE64` | `.p12` 证书 base64（macOS `base64 -b0 dev.p12`） |
   | `IOS_P12_PASSWORD` | p12 密码 |
   | `IOS_PROVISION_BASE64` | `.mobileprovision` 描述文件 base64 |
   | `IOS_TEAM_ID` | Apple Developer Team ID（10 位） |
   | `IOS_BUNDLE_ID` | 可选，默认 `com.example.cmccsign` |
   | `KEYCHAIN_PASSWORD` | 可选，临时 keychain 密码 |

3. **Actions** → **Build IPA** → **Run workflow**（或 push 后自动触发）。
4. 跑完点进 run，页面底部 **Artifacts** 下载 `CmccSignApp-IPA`（zip，解开是 `CmccSignApp-signed.ipa`）。
5. 真机安装：Sideloadly / AltStore / 爱思助手导入，或 Xcode Organizer。

### 方式 B：GitHub Actions 无证书 → unsigned IPA → 本地自签

不配任何 Secrets，直接 push / 手动触发。云端用 **ad-hoc 签名**（无需证书，保留完整 `_CodeSignature` 结构）出 `CmccSignApp-unsigned.ipa`，下载后：

- **最简单（无需开发者证书）**：Sideloadly / AltStore 用 Apple ID 签名安装（免费证书 7 天有效）。
- **有 p12 + 描述文件**：用 `scripts/sign_with_zsign.sh`（macOS / Linux / WSL）：

  ```bash
  # 下载 zsign: https://github.com/zhlynn/zsign/releases/latest
  tar xzf zsign-linux-x86_64.tar.gz
  cp CmccSignApp-unsigned.ipa dev.p12 dev.mobileprovision zsign /path/to/sign/
  cd /path/to/sign
  P12_PWD=你的密码 ./sign_with_zsign.sh CmccSignApp-unsigned.ipa CmccSignApp-signed.ipa
  ```

  Windows 原生：`scripts/sign-windows.bat`（需 VS2022 编译 zsign，或改用 WSL）。
  国内下载 release 可挂代理：`https://ghproxy.net/https://github.com/zhlynn/zsign/releases/download/v1.1.3/...`

### 方式 C：Mac 本地 Xcode

双击 `CmccSignApp.xcodeproj` → 选 Team → Product → Archive → Distribute → 导出 IPA。

## 二、工程内容

- **WKWebView** 加载 `assets/index.html`（与 Android v2.8 同一套科技梦幻 H5）
- **CMCC shim**：Android 同步 bridge 映射成 iOS（一键查/跳官方页走原生，查询类走本地状态）
- **一键查直连**（`Onekey.swift` + `Crypto.swift`）：CommonCrypto AES-128-CBC + MD5 私有签名，URLSession 直连 `clientaccess.10086.cn` 三接口，用 `assets/seed.json` 的 `onekey` 模板
- **CoreMotion 陀螺仪**（`ViewController.swift`）：25Hz 加速计 → `window.__onTilt`，驱动 3D 分层视差
- 4 套头部特写立绘（nebula / aurora / starlight / cyber）

## 三、工程结构（已修复）

- `project.pbxproj`：19 个对象 UUID 全唯一，project/target 配置列表分离，PBXBuildFile 顶层定义，assets 为 **folder reference**（保留 `assets/portrait/` 目录结构，H5 相对路径才有效）。
- `xcshareddata/xcschemes/CmccSignApp.xcscheme`：shared scheme，CI 的 `-scheme CmccSignApp` 才能找到。
- `.github/workflows/build-ipa.yml`：双模式打包（有 Secrets 走 signed，无 Secrets 走 unsigned）。
- `scripts/`：zsign 自签脚本（macOS/Linux/WSL + Windows bat）。

## 四、文件结构

```
CmccSignApp.xcodeproj/
  project.pbxproj
  xcshareddata/xcschemes/CmccSignApp.xcscheme
.github/workflows/build-ipa.yml
CmccSignApp/
  AppDelegate.swift          入口
  ViewController.swift       WKWebView + shim 注入 + CoreMotion
  Bridge.swift               JSBridge + 一键查异步派发
  Onekey.swift               一键查三接口直连 + 真值解析
  Crypto.swift               AES-128-CBC + MD5
  Info.plist                 版本 2.8 / ATS
  assets/index.html          科技梦幻 H5（v2.8）
  assets/seed.json           一键查凭证模板
  assets/portrait/*.webp     4 套立绘
scripts/
  sign_with_zsign.sh         macOS/Linux/WSL 自签
  sign-windows.bat           Windows 自签
  ExportOptions.plist        导出配置模板
```

## 五、边界（如实）

- iOS 版未打包 Chaquopy/Python，自动化任务（登录/豆苗/周三/签到）bridge 返回明确提示，不伪造结果；首页一键查真值不受影响。
- 凭证失效需重抓包替换 `assets/seed.json` 的 `onekey` 模板再重新打包。
- GitHub Actions 免费额度：私有仓库每月 2000 分钟，公开仓库不限；macOS runner 按 10× 计费（一次编译约 3-5 分钟 → 扣 30-50 分钟额度）。
- 免费 Apple ID 证书 7 天过期需重签；付费开发者证书 1 年。
- 本机（Windows）**未编译未验签**；pbxproj 只做结构校验（UUID 唯一性、引用完整性、scheme XML、YAML 语法），真实编译由 Actions 完成。
