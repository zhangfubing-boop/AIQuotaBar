# AIQuotaBar (v1.2.1 正式版)

轻量级原生 macOS（Apple Silicon）状态栏小工具，使用纯 SwiftUI + AppKit 编写，零第三方依赖。

## 功能概览
- **Gemini 剩余额度**：支持网页版（`gemini.google.com/usage`）与 Gemini CLI 双通路。
- **ChatGPT Codex 剩余额度**：读取本机 `~/.codex/auth.json`，展示 5 小时窗口、每周限额与 Pace 均匀消耗参考线。
- **WorkBuddy 剩余积分**：支持国内版（`workbuddy.cn` / `codebuddy.cn`）与海外版（`workbuddy.ai`）切换。
- **实时网络 & 系统监控**：底层 `getifaddrs` 实时上下行网速（顶栏 2 秒 EMA 平滑防抖 + 面板 48 秒波形图），以及本机 CPU / 内存占用。
- **自由组合顶栏**：支持任意勾选顶栏显示项、3 套配色主题与高对比度色点区分。

## 本地编译与安装
```bash
./build.sh
```
双击 `安装并设为开机自启.command` 即可安装到 `/Applications/AIQuotaBar.app` 并配置登录自动启动。

## 隐私说明
所有凭证与 Cookie 仅保存在本机用户目录（`~/.codex`、`~/.gemini`、`~/.config/aiquotabar`），本仓库不包含任何个人密钥或账号信息。
