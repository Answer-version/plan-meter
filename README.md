# PlanMeter

**中文** | [English](README_EN.md)

> macOS 菜单栏里的原生 **AI 套餐额度仪表盘** —— 一眼掌握 Claude、Codex、Gemini、Antigravity 的真实套餐档位、剩余额度、消耗节奏与重置时间。

![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)
![Local Only](https://img.shields.io/badge/Privacy-100%25%20Local-10A37F)

<p align="center">
  <img src="docs/preview.png" alt="PlanMeter 面板预览" width="380" />
</p>

*（示例数据渲染，展示真实布局与时间进度叠层效果）*

---

## 核心特性

- **真实套餐档位**：直接读取各厂商账户接口，展示真实订阅等级（如 `Max 20x`、`Pro`、`Plus`、`Business`、`Google AI Pro`、`Free`），而不是根据 token 估算。
- **时间进度叠层 + 消耗节奏判断**：
  - 用量条按 75% / 90% 阈值自动变色；
  - 背后叠加当前窗口已流逝时间的浅色进度与高对比度竖线标记，并直接算出节奏差值（如 `偏快 +14%`、`富余 13%`、`持平`），一眼看出额度是否消耗过快。
- **重置倒计时 + 精确重置时刻**：同时显示剩余倒计时与本地绝对时间（如 `2 小时 14 分后重置 · 19:15`、`明天 09:01`、`周五 12:01`），窗口归零后自动触发单厂商刷新。
- **高度可定制的菜单栏（刘海屏友好）**：
  - 支持 **迷你水位图**（约 `26pt` 超窄宽度一排显示全部启用厂商剩余水位）、**最低剩余**、**指定单个厂商**、**仅图标** 四种模式；
  - 支持 **剩余 %** 与 **已用 %** 口径切换（可选同步到面板卡片），以及 **厂商简称（如 `CL 58%`）** 开关；
  - 仪表盘指针图标随真实剩余水位动态变化，悬停 Tooltip 查看全部已启用厂商汇总。
- **全局快捷键 & 智能通知**：
  - 默认支持 `⌥⌘P` 全局呼出/收起面板（基于 Carbon `RegisterEventHotKey`，无需辅助功能权限）；
  - 可选开启 macOS 系统通知：窗口消耗跨过预警阈值（80%~95%）时预警，耗尽重置恢复时提醒。
- **单厂商独立刷新与 429 冷却保护**：每张卡片都有独立的刷新按钮，单点重试不会连累其他厂商；遇到 HTTP 429 时解析 `Retry-After` 自动退避，避免触发更严格限流。
- **低功耗原生设计**：零后端、纯 Swift + SwiftUI + AppKit，面板关闭时零 1 秒空转轮询；按定时周期与窗口重置时刻精准休眠，支持休眠唤醒与网络恢复自动刷新，以及点击外部自动收起。
- **原生开机自启动**：基于 macOS `SMAppService` 一键开关「登录 macOS 时自动启动」，开机自启时静默驻留菜单栏。
- **中英双语 & 自动检查更新**：界面默认跟随系统语言自动切换中文/英文（设置页支持手动切换即时生效）；每 24 小时静默检查 GitHub Releases，并支持一键手动检查更新。
- **紧凑视图与快捷操作**：一键切换标准/紧凑视图；拖拽左侧手柄或上下箭头调整厂商顺序；面板高度自适应内容，支持 `⌥⌘P`、`⌘R`、`⌘,`、`Esc`。

---

## 快速安装

### 方式一：Homebrew 一键安装（推荐）

```bash
brew install --cask --no-quarantine Answer-version/tap/planmeter
```

升级到最新版：

```bash
brew upgrade --cask Answer-version/tap/planmeter
```

### 方式二：下载预编译包

前往 [GitHub Releases](https://github.com/Answer-version/plan-meter/releases) 下载 `PlanMeter-v*-macos-universal.zip`（支持 Apple Silicon & Intel），解压后拖入 `/Applications`。

### 方式三：源码本地编译

需要 macOS 13.0+ 与 Command Line Tools（`xcode-select --install`）：

```bash
git clone https://github.com/Answer-version/plan-meter.git
cd plan-meter
make install
```

> 首次打开如果被 macOS Gatekeeper 拦截，右键 `PlanMeter.app` → **打开**，或执行：
> ```bash
> xattr -dr com.apple.quarantine /Applications/PlanMeter.app
> ```

---

## 数据来源与凭据复用

PlanMeter 不需要单独登录账号，直接复用本机已安装的各厂商 CLI / App 登录态：

| 厂商 | 凭据来源 | 额度接口 | 套餐档位来源 |
|---|---|---|---|
| **Claude** | `~/.claude/.credentials.json` 或 Keychain `Claude Code-credentials` | `api.anthropic.com/api/oauth/usage` | `subscriptionType` / `rateLimitTier` |
| **Codex** | `~/.codex/auth.json`（支持 `CODEX_HOME`） | `chatgpt.com/backend-api/wham/usage`，失败回退本机 `codex app-server` | JWT `chatgpt_plan_type` / 接口 `plan_type` |
| **Gemini** | **Gemini App**：内置 WebKit 登录 `gemini.google.com/usage`（或手动 Cookie）<br>**Gemini CLI**：`~/.gemini/oauth_creds.json` | **Gemini App**：`gemini.google.com/_/BardChatUi/graphql/.../executeQuery`<br>**Gemini CLI**：`cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota` | `subscriptionTier` / `paidTier.name` |
| **Antigravity** | Keychain `gemini` / `antigravity` | `cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` + `daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` | `paidTier.name` / `currentTier.id` |

### 隐私与安全说明

- **100% 本地运行**：所有请求只直连各厂商官方域名，无中转服务器、无遥测、无第三方统计。
- **令牌不落盘、不打日志**：访问令牌仅在内存中使用（含进程内短期缓存，避免频繁换 token）；`UserDefaults` 仅保存额度快照与界面偏好，绝不写入令牌。
- **防卡死 Keychain 读取**：通过系统 `/usr/bin/security` 带 5 秒超时并发读取，避免系统授权弹窗卡死刷新流程。若首次弹出钥匙串授权框，点击 **「始终允许」** 即可。

---

## 常用操作与快捷键

- **左键菜单栏图标**：打开 / 关闭面板；在 Finder 或 Launchpad 再次点击应用也会直接弹出面板。
- **右键菜单栏图标**：打开面板 / 立即刷新全部 / 退出。
- **面板内快捷键**：
  - `⌘R`：立即刷新全部已启用厂商
  - `⌘,`：打开 / 关闭设置页
  - `Esc`：退出设置页或关闭面板
- **卡片单点刷新**：点击每张卡片右上角的 `↻` 图标，仅刷新该厂商；遇到异常时可点击「复制诊断」复制脱敏后的状态码与错误信息。

---

## 开发与调试

```bash
make build     # 编译并组装 build/PlanMeter.app
make run       # 编译并直接运行
make test      # 编译并运行冒烟测试
make install   # 编译、安装到 /Applications 并重启
make clean     # 清理构建产物
```

调试工具与环境变量：

```bash
# 终端里直接抓取各厂商真实快照（排查接口/凭据）
./scripts/probe.sh
./scripts/probe.sh claude codex

# 静默启动（不弹出面板）
./build/PlanMeter.app/Contents/MacOS/PlanMeter --background

# 使用示例数据离屏渲染预览图（不需要录屏权限）
PLANMETER_RENDER_PREVIEW=/tmp/planmeter.png ./build/PlanMeter.app/Contents/MacOS/PlanMeter
```

### 目录结构

```text
Sources/
  PlanMeterCore/        纯 Foundation 核心逻辑（数据模型、格式化、HTTP、凭据与四大 Provider）
    Providers/          Claude / Codex / Gemini / Antigravity
  PlanMeter/            macOS 菜单栏 App 生命周期、状态管理、开机自启与 SwiftUI 界面
    UI/                 PopoverView / ProviderCard / QuotaBar / SettingsView / Theme
Tests/
  PlanMeterCoreTests/   XCTest 单元测试（Xcode / SwiftPM 环境可用 swift test）
  Smoke/                独立冒烟测试入口（make test）
Tools/
  Probe/                命令行实时探针工具（./scripts/probe.sh）
scripts/                编译、测试、安装、图标生成脚本
```

---

## 已知限制

- 各厂商额度接口均属于内部接口，字段与限流策略可能随版本变动；解析失败时会如实提示错误并支持复制诊断信息，不会伪造数据。
- **Claude** 令牌过期后不会主动轮换 refresh token（避免干扰 Claude Code 自身会话），重新打开 Claude Code 登录即可。
- **Gemini** 支持两种数据源（设置页可切换「自动 / Gemini App / Gemini CLI」）：
  - **Gemini App**（推荐，与 macOS `Gemini.app` 及网页版共用 5 小时 + 每周额度）：点击卡片或设置页里的「登录 Gemini App」在内置窗口完成 Google 登录即可，Cookie 仅保存在本机 WebKit 私有存储中（不读取其他浏览器钥匙串），也支持手动粘贴 Cookie。
  - **Gemini CLI**：读取 `~/.gemini/oauth_creds.json` 的每日额度（不支持 API Key / Vertex AI）。刷新令牌时会自动从本机已安装的 `gemini-cli` 读取 OAuth 客户端，也可通过 `GEMINI_OAUTH_CLIENT_ID` / `GEMINI_OAUTH_CLIENT_SECRET` 或 `~/Library/Application Support/PlanMeter/gemini-oauth-client.json` 指定。
- **Antigravity** 刷新令牌时优先从本机已安装的 `Antigravity.app` 分块探测客户端并缓存至 `~/Library/Application Support/PlanMeter/antigravity-oauth-client.json`（权限 `0600`），也支持环境变量覆盖。

---

## 致谢与协议

各厂商接口适配思路参考了开源社区项目：`steipete/CodexBar`、`momenbuilds/throttle`、`clampist/ai-usage`、`ninedter/llm-usage-tracker`。PlanMeter 为独立实现的轻量原生 macOS 应用。

本项目基于 [MIT License](LICENSE) 开源。
