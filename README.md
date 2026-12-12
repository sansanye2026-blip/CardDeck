<div align="center">

<img src="docs/images/01-hero-showcase.png" alt="AI 卡包 CardDeck 纯白简约主视觉" width="100%" />

# AI 卡包 · CardDeck 2.12.0 内测版

**[下载 macOS 通用安装包（DMG）](https://github.com/sansanye2026-blip/CardDeck/releases/download/v2.12.0-beta.1/CardDeck-2.12.0-beta.1-universal.dmg)**　·　[版本说明与校验值](https://github.com/sansanye2026-blip/CardDeck/releases/tag/v2.12.0-beta.1)　·　[反馈问题](https://github.com/sansanye2026-blip/CardDeck/issues)

**为 macOS 打造的极简常驻 AI 工作台 — 一栏收纳所有 AI 桌面端、CLI 终端、创作平台与网络代理**

*A minimal native macOS workspace rail that unifies all your AI desktop apps, CLI agents, creative studios, and proxy tools into one fluid 120Hz Liquid Glass deck.*

![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-141518?style=flat-square&logo=apple&logoColor=white)
![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?style=flat-square&logo=swift&logoColor=white)
![Metal 120Hz](https://img.shields.io/badge/Metal-120Hz%20ProMotion-0071E3?style=flat-square)
![License MIT](https://img.shields.io/badge/License-MIT-6E6E73?style=flat-square)

</div>

---

## 安装内测版

当前发布为 **2.12.0 内测版 1（build 33）**，面向 macOS 14 及以上版本，通用安装包包含 Apple Silicon 和 Intel 两种架构。源码和安装包均可公开下载。

1. 下载上方 DMG，打开后将 CardDeck 拖入“应用程序”文件夹，再从那里启动。
2. 内测包采用临时签名，尚未经过 Apple 公证。首次打开若提示无法验证开发者，请先核对发布页的 SHA-256。确认来源可信后，可按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 在“系统设置 → 隐私与安全性”中选择“仍要打开”。
3. 托管原生窗口需要辅助功能权限。屏幕录制权限用于可选的配色联动。任务状态读取默认开启，可在“偏好设置 → 工作台”中关闭。

本次更新处理了悬停浮卡反复开合、重进卡包时重新拉起已关闭应用、分屏跟随和快捷键错选等问题。部分客户端的完整切换仍会超过 50 毫秒。反馈问题时请附 macOS 版本、设备架构、操作步骤和预期结果，截图请隐去会话内容。

## 为什么做 AI 卡包？

当你同时使用 **Antigravity、Codex / ChatGPT、MiniMax Code、Claude、Gemini、OpenCode、Cherry Studio、Flova** 以及 **Claude Code / Codex CLI / Clash Verge** 时，桌面往往会迅速变成一团散落的窗口，系统程序坞也被十几个图标挤满。

**CardDeck（AI 卡包）** 用一根极简的 `68pt` 常驻卡槽栏重新组织它们——不套壳、无双标题栏、不篡改第三方应用，让每一个原生 macOS 窗口都能在你的工作台里丝滑切换、并排分屏、随时归位。

---

## 核心功能演示

### 1. 120Hz Metal 液态玻璃水滴 & 应用左侧栏 1:1 实时融合

<img src="docs/images/02-liquid-theme-sync.png" alt="液态玻璃水滴与实时色彩融合" width="100%" />

- **原生 Metal GPU 液态水滴**：基于 `CADisplayLink` 与自定义 Metal Shader 驱动，中心 0% 模糊锐利放大，边缘呈现细腻凸面折射与 RGB 棱镜微光，移动时带物理弹簧果冻拉伸。
- **应用左侧栏主色实时采样**：授权屏幕录制后，通过无阴影独立窗口净图 + 3D 主导色簇算法自动提取目标应用完整左侧栏主色（过滤选中灰条、文字与图标），浅色纯白与深色曜石自动无缝切换。
- **克制的视觉纪律**：有后台任务运行时，侧边栏整体底色绝不改变，仅在对应运行中图标外缘点亮柔和琥珀呼吸环。

---

### 2. 四大高频原生交互

<img src="docs/images/03-core-features.png" alt="四大核心交互功能演示" width="100%" />

- **iPhone 桌面级长按拖动排序**：长按任意图标 `0.3s` 触发触控板震动并弹性浮起，兄弟图标进入对称轻摇并实时弹簧让位，支持竖栏 / 展开栏 / 顶部横栏与边缘自动滚屏。
- **后台任务实时监测 & 高斯模糊浮现 HUD**：纯本地只读感知运行中的 AI 任务，悬停图标丝滑展开高排版任务卡片（CPU、内存、当前状态、一键切换 / 分屏 / 归位）。
- **双卡并排分屏 & 极速快切**：按住 `⌥` 点击任意卡片即刻开启双屏对比，中缝可拖拽调比例或双击等宽；原生内置 SwiftTerm 终端卡与网页卡，按 `⌃⌥空格` 随时极速换卡。
- **全场景分组收纳 & 全部退出白名单**：内置「编程 Agent」「对话与综合」「AI 创作平台（Flova）」「办公协作」「网络代理（Clash Verge / CatBox / 二猫云 等）」自动发现预设；点击左下角电源键「全部退出」时自动跳过白名单应用（默认保护 Clash 不断网），也可在设置页自由管理。

---

### 3. 程序坞精简与启动行为

<img src="docs/images/04-clean-dock-privacy.png" alt="程序坞精简与隐私安全" width="100%" />

- **一键精简系统程序坞**：开启后备份 Dock 布局，移出已接入应用的常驻固定图标，关闭时可恢复。macOS 仍会显示正在运行的第三方应用图标。
- **启动零打扰**：默认重新打开 AI 卡包时不自动拉起任何软件、不恢复上次关闭的应用，仅安静展示常驻侧边栏待命（可在设置中按需开启会话恢复）。

---

## 快捷键速查

| 功能 | 操作方式 |
| --- | --- |
| 切换卡片 | 单击侧边栏图标 / 按住滑动水滴 / `⌃⌥1` – `⌃⌥9` |
| 长按拖动排序 | 长按图标 `0.3s` 浮起后拖动，松手自动保存 |
| 切回上一张卡 | `⌃⌥←` |
| 极速快切面板 | `⌃⌥空格`（`↵` 切换，`⌥↵` 直接加入右侧分屏） |
| 双卡并排分屏 | 按住 `⌥` 点击卡片，或通过悬停任务卡一键加入分屏 |
| 弹出独立 / 收回 | `⌃⌥P` 或右键菜单 |
| 隐藏 / 唤起工作台 | `⌃⌥H` 或顶部菜单栏图标 |
| 拖动侧边栏位置 | 按住侧边栏顶部拉手自由拖动（支持跨屏与左右停靠翻转，双击切换铺满） |
| 退出全部应用 | 点击左下角电源键或 `⌘Q`（自动跳过白名单保护应用） |

---

## 隐私与权限说明

CardDeck 自身坚持 **Local-First（纯本地运行）**：
- **卡包自身零遥测、零账号、不上传任何本机数据**：CardDeck 不会发起任何统计、上报或账号同步请求；用户主动添加的「网页卡片」或内置终端内运行的外部命令，会按你自己的访问行为与对应站点/工具通信。
- **辅助功能（Accessibility）**：仅用于通过 macOS 官方 `AXUIElement` API 将你主动选中的桌面应用窗口对齐到主舞台、枚举多窗口列表及支持双向拖动跟随。
- **屏幕录制（Screen Recording，可选）**：仅在你手动授权且开启「应用配色联动」后，通过 `ScreenCaptureKit` 在本机内存中抓取当前受管窗口缩略帧（优先无阴影独立窗口），随即仅对贴靠侧的侧边栏区域统计主导 RGB 色彩并立刻丢弃图像数据；不录像、不落盘保存截图、不联网传输。不授权也可正常使用内置校准配色。
- **本机 AI 任务状态读取（默认开启，可关闭）**：开启「偏好设置 → 工作台 → 读取本机 AI 客户端状态日志」时，CardDeck 会以**纯本机只读**方式读取以下外部客户端的运行状态，以判断任务是否执行中并在悬停任务卡展示会话标题（可在设置中随时关闭，关闭后完全不访问外部应用文件）：
  - MiniMax Code：`~/.minimax/v2/sqlite/runtime-state.sqlite`（读取 turn 租约、可见会话标题与后台任务状态）
  - Antigravity：`~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl`（读取尾部生命周期状态）
  - Codex：`~/.codex/state_5.sqlite` 及对应 rollout JSONL（读取会话标题与 `task_started` / `task_complete` 生命周期事件）
- **内置终端剪贴板安全**：默认禁止终端内程序通过 OSC 52 读取或写入系统剪贴板（OSC 52 读取始终禁止；写入需在设置中显式开启），用户手动 `⌘C` / `⌘V` 复制粘贴不受影响。
- **程序坞（Dock）精简与恢复**：仅在你开启程序坞精简或自动隐藏时修改 `com.apple.dock` 的 `persistent-apps` / `recent-apps` / `autohide`，所有操作均先校验备份落盘，恢复时先校验系统写入成功再清理备份。

---

## 从源码构建

环境要求：**macOS 14.0+**（推荐 macOS 26+ 以体验原生 `NSGlassEffectView` 液态玻璃）、**Swift 6.0+** 和 Xcode Command Line Tools。此内测版使用 Swift 6.3.2 构建。

```bash
# 1. 克隆仓库
git clone https://github.com/sansanye2026-blip/CardDeck.git
cd CardDeck

# 2. 构建并打包签名的 macOS 应用（Apple Silicon 快速构建）
CARDDECK_ARCHS=arm64 ./scripts/build_app.sh

# 如需构建 Universal 通用架构（arm64 + x86_64）
./scripts/build_app.sh

# 3. 安装并启动
cp -R build/CardDeck.app /Applications/
open /Applications/CardDeck.app
```

> 构建脚本默认选取本机可用的代码签名身份，也可以显式传入 `CARDDECK_SIGN_IDENTITY=-` 使用临时签名。更换构建或签名后，macOS 可能要求重新授予辅助功能或屏幕录制权限。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
