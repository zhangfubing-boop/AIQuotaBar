# AIQuotaBar (v1.3.3)

轻量级原生 macOS（Apple Silicon）状态栏小工具，使用纯 SwiftUI + AppKit + IOKit 编写，零第三方依赖。

## 功能概览
- **Antigravity 剩余额度**：支持同步 Antigravity 桌面端与 `agy` CLI 共享额度（Gemini 模型池 5h 窗口、每周限额与第三方模型池），支持顶栏独立色点与开关，不读取系统钥匙串。
- **Gemini 网页版剩余额度**：直连 `gemini.google.com/usage` 同步 5 小时与每周额度。
- **ChatGPT Codex 剩余额度**：读取本机 `~/.codex/auth.json`，展示 5 小时窗口、每周限额与 Pace 均匀消耗参考线。
- **WorkBuddy 剩余积分**：支持国内版（`workbuddy.cn` / `codebuddy.cn`）与海外版（`workbuddy.ai`）切换。
- **本机 LM Studio 状态（新增）**：每 5 秒探测本机 LM Studio 服务（默认端口 1234）在线状态与当前加载模型名，支持顶栏精简展示与系统卡片详情查看。
- **近 30 天用量热力图**：支持一键展开/收起近 30 天日级消耗热力图与今日累计消耗统计。
- **实时网络 & 系统监控**：底层 `getifaddrs` 实时上下行网速（顶栏 2 秒 EMA 平滑防抖 + 面板 48 秒波形图），以及本机 CPU / GPU / 内存占用与 Gemini/Codex 接口延迟探测。
- **自由组合顶栏**：支持任意勾选顶栏显示项、3 套配色主题与高对比度色点区分。

## 本地编译与安装
```bash
./build.sh
```
双击 `安装并设为开机自启.command` 即可替换旧版、安装到 `/Applications/AIQuotaBar.app` 并配置登录自动启动。

## 隐私说明
所有登录会话与 Cookie 仅保存在本机用户目录（`~/.codex`、`~/.gemini`、`~/.config/aiquotabar`）及系统 WebView 容器中，不读取 macOS 钥匙串，本仓库不包含任何个人密钥或账号信息。
