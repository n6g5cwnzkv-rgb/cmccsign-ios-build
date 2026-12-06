#!/usr/bin/env bash
# zsign 自签脚本 —— 在 macOS / Linux / WSL 下运行
# 下载 zsign: https://github.com/zhlynn/zsign/releases/latest
#   macOS Apple Silicon: zsign-macos-arm64.tar.gz
#   Linux x86_64:        zsign-linux-x86_64.tar.gz
# GitHub Actions accelerated download:
#   https://ghproxy.net/https://github.com/zhlynn/zsign/releases/download/v1.1.3/zsign-linux-x86_64.tar.gz
set -euo pipefail

ZSIGN=${ZSIGN:-./zsign}
IPA_IN=${1:-CmccSignApp-unsigned.ipa}
IPA_OUT=${2:-CmccSignApp-signed.ipa}
P12=${P12:-dev.p12}
PROV=${PROV:-dev.mobileprovision}
P12_PWD=${P12_PWD:-}
BUNDLE_ID=${BUNDLE_ID:-com.example.cmccsign}
DISPLAY_NAME=${DISPLAY_NAME:-星轨签到}

if [ ! -x "$ZSIGN" ]; then
  echo "[!] 找不到 zsign 可执行文件，设置 ZSIGN 环境变量或放到本目录" >&2
  exit 1
fi
for f in "$IPA_IN" "$P12" "$PROV"; do
  [ -f "$f" ] || { echo "[!] 缺少文件: $f" >&2; exit 1; }
done

echo "[*] 检查证书..."
"$ZSIGN" -C "$P12" ${P12_PWD:+-p "$P12_PWD"} || true

echo "[*] 开始签名: $IPA_IN -> $IPA_OUT"
"$ZSIGN" -f \
  -k "$P12" ${P12_PWD:+-p "$P12_PWD"} \
  -m "$PROV" \
  -b "$BUNDLE_ID" \
  -n "$DISPLAY_NAME" \
  -r 2.8 \
  -z 9 \
  -o "$IPA_OUT" \
  "$IPA_IN"

echo "[*] 验签:"
"$ZSIGN" -C "$IPA_OUT"
echo "[OK] 输出 $IPA_OUT —— 用 Sideloadly / AltStore / 爱思助手安装"
