@echo off
chcp 65001 >nul
REM Windows 自签：GitHub Actions 产出的 unsigned IPA 在这里重签
REM 前提：已构建 zsign Windows 版（VS2022 打开 zsign/build/windows/vs2022/zsign.sln）
REM       或用 WSL 运行 sign_with_zsign.sh
setlocal

set ZSIGN=%~dp0zsign.exe
set IPA_IN=%~dp0CmccSignApp-unsigned.ipa
set IPA_OUT=%~dp0CmccSignApp-signed.ipa
set P12=%~dp0dev.p12
set PROV=%~dp0dev.mobileprovision
set P12_PWD=
set BUNDLE_ID=com.example.cmccsign
set DISPLAY_NAME=星轨签到

if not exist "%ZSIGN%" (
  echo [!] 找不到 zsign.exe
  echo     方案A: VS2022 编译 https://github.com/zhlynn/zsign 的 build/windows/vs2022/zsign.sln
  echo     方案B: 用 WSL 运行 sign_with_zsign.sh
  echo     方案C: 推荐 —— 直接在 GitHub Actions 配证书 Secrets，自动出 signed IPA
  goto :end
)
if not exist "%IPA_IN%" ( echo [!] 缺少 %IPA_IN% & goto :end )
if not exist "%P12%" ( echo [!] 缺少 %P12% & goto :end )
if not exist "%PROV%" ( echo [!] 缺少 %PROV% & goto :end )

echo [*] 签名中...
if "%P12_PWD%"=="" (
  "%ZSIGN%" -f -k "%P12%" -m "%PROV%" -b "%BUNDLE_ID%" -n "%DISPLAY_NAME%" -r 2.8 -z 9 -o "%IPA_OUT%" "%IPA_IN%"
) else (
  "%ZSIGN%" -f -k "%P12%" -p "%P12_PWD%" -m "%PROV%" -b "%BUNDLE_ID%" -n "%DISPLAY_NAME%" -r 2.8 -z 9 -o "%IPA_OUT%" "%IPA_IN%"
)

if exist "%IPA_OUT%" (
  echo [OK] 已生成 %IPA_OUT%
  echo      用 Sideloadly / AltStore / 爱思助手安装
) else (
  echo [FAIL] 签名失败
)
:end
pause
