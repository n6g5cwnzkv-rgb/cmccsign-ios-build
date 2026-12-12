# QQMusicCoin iOS — 设计依据（从 CoinPilot 1.2.6 逆向提炼）

## 来源
- 输入：`D:\mCloudDownload\qq音乐内置模块.apk.1`
- 本体：官方 QQ 音乐客户端 + LSPatch 二次打包
- 内置模块：`assets/npatch/modules/local.qmusic.mobile.apk`
  - name=CoinPilot version=1.2.6 author=afwfv
  - scope=com.tencent.qqmusic, entry=local.qmusic.mobile.MainHook
  - 描述：QQ Music coin-center task runner (LSPosed): parent task -> its double sub-tasks -> next parent,
    server Progress decides when a task is done, video no-fill falls back to the text-ad channel.

## 功能本质
CoinPilot 不是独立 App，是寄生在 QQ 音乐里的 Xposed hook 模块，自动化"金币中心"任务：
1. hook WebView 从 React Fiber 抓 `ActID` / `ActTaskModule`(TaskList) / `fromID`
2. 调用金币中心 CGI（走 App 内部 CGI bridge + 官方签名）：
   - `music.activeCenter.ActTaskNewSvr`
   - `GetTaskModuleList` / `GetTaskModules` / `GetTaskInfos` / `GetTaskDoubleTasks`
   - `AwardTaskPrize`（领奖） / `TaskActDataReport`（上报） / `TaskFinish` / `DoShare` / `DoReply`
3. 任务模型：父任务(parent) → 双子任务(double sub-tasks) → 下一个父任务；
   完成判定以服务端返回的 `Progress` 为准，不靠本地计时
4. 广告：hook GDT/TME 广告 SDK（`com.tencentmusic.ad.*` / `com.qq.e.*`），
   视频广告无填充(no-fill)时回退文字广告通道；监听曝光/关闭/完成/奖励事件
5. 防跳转：hook Activity/PendingIntent/ContextImpl，拦截广告落地页跳转
6. 有 license 授权校验（`qmm_activation` / `machine2` / SHA-256 码 / `libqguard.so`）

## iOS 移植决策
APK 是 ART 字节码 + Linux .so + Xposed hook，iOS 无对应运行时，**不可二进制转换**。
等价实现方案（本工程采用）：
- WKWebView 直接加载官方金币中心 H5：
  `https://i2.y.qq.com/n3/coin_center/pages/client_v1/index.html?_hidehd=1&_hdct=2&_miniplayer=1`
  （已验证可直连；自带签名 music-react SDK + 广告 SDK + 全部任务 CGI 逻辑）
- Swift 注入控制脚本，等价复刻 CoinPilot 任务驱动策略：
  自动识别"看视频领金币/看广告领金币/领金币/赚金币"按钮 → 依服务端 Progress 判定完成
  → 领奖 → 进入下一任务；视频无填充回退文字广告通道
- 用户导入 QQ 音乐抓包（cookie）登录，签名/广告/领奖全走官方 H5，可靠性最高
- 双版本共用同一 Swift 桥与任务引擎，仅 H5 皮肤不同：
  - 原版：还原金币中心原生界面风格
  - 自定义版：动漫梦幻风 + 自定义背景图 + 透明度/玻璃面板/圆角可调

## CGI 协议（Swift 直连备用通道）
POST `https://u6.y.qq.com/cgi-bin/musics.fcg`
body: `[{"module":"music.activeCenter.ActTaskNewSvr","method":"<METHOD>","param":{...}}]`
公共参数：`platform:h5, format:json, inCharset:utf-8, outCharset:utf-8, notice:0, needNewCode:1`
签名：`sign = md5(拼接串)`（music-react 的 `$e`，请求 URL 参数 `sign=` 注入）
关键 method：
| method | param | 用途 |
|---|---|---|
| GetTaskModuleList | actID | 任务模块列表 |
| GetTaskModules | actID | 任务模块 |
| GetTaskInfos | actID | 父任务列表(含 ID/State/Progress/Type/TaskMaxTimes/TargetNum) |
| GetTaskDoubleTasks | actID, taskID | 双子任务 |
| AwardTaskPrize | actID, taskID | 领奖 |
| TaskActDataReport | actID, ... | 行为上报 |

任务状态由服务端 `Progress` 判定（本地不臆测完成）。
类型 `Type=1003` 为广告任务。

## 常量（CoinPilot 实测）
- 广告等待窗口：15s / 18s / 21s / 35s（多档，d 类）
- 双子任务间隔、状态缓存 30s / 60s / 180s
- 先广告后非广告混合策略：连续广告 >=2 时插入一个非广告任务
