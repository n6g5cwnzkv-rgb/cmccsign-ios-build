@echo off
chcp 65001 >nul
REM ============================================================
REM  一键 push 到 GitHub —— 触发 Actions 自动打包 IPA
REM  用法：1) 在 GitHub 网页新建一个空仓库（不要勾 README/.gitignore）
REM       2) 复制仓库地址（HTTPS，形如 https://github.com/你的名/仓库名.git）
REM       3) 双击本脚本，粘贴地址回车
REM  首次 push 会弹 GitHub 登录 —— 用你刚才设备验证过的账号登录即可
REM ============================================================
setlocal
cd /d "%~dp0"

set /p REPO_URL="粘贴 GitHub 仓库地址（HTTPS）: "
if "%REPO_URL%"=="" ( echo [!] 地址为空 & goto :end )

echo [*] 设置远程...
git remote remove origin 2>nul
git remote add origin "%REPO_URL%"

echo [*] 切换 main 分支...
git branch -M main

echo [*] Push 中（首次会弹 GitHub 登录）...
git push -u origin main
if errorlevel 1 (
  echo.
  echo [FAIL] push 失败。常见原因：
  echo   1) 登录窗口没完成 —— 重新运行本脚本
  echo   2) 仓库不是空的（建仓时勾了 README）—— 换空仓库或先 pull
  echo   3) 网络问题 —— 挂代理后重试
  goto :end
)

echo.
echo [OK] push 完成！
echo   下一步：打开 GitHub 仓库 → Actions 标签 → 等 "Build IPA" 跑完
echo   → 点进 run → 页面底部 Artifacts 下载 CmccSignApp-IPA
:end
pause
