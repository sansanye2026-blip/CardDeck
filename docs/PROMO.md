# AI 卡包（CardDeck）开源发布与宣传文案包（纯白简约风 · 零隐私）

> 以下所有文案与 `docs/images/` 下的 4 张纯白底演示图均经过完整隐私脱敏，可直接用于 GitHub、小红书、即刻、V2EX 与 X (Twitter)。

---

## 1. GitHub 仓库元信息

- **Repository Name**: `CardDeck`
- **Description（中英双语，≤160 字符）**:
  > Minimal native macOS AI workspace rail with 120Hz Metal Liquid Glass, live sidebar color sync, iPhone-style drag reorder & Dock cleanup.
- **Topics（推荐标签）**:
  `macos` `swift` `swiftui` `metal` `liquid-glass` `ai-workspace` `window-manager` `productivity` `claude-code` `codex`

---

## 2. GitHub Release Notes (`v2.11.0`)

```markdown
## AI 卡包 · CardDeck v2.11.0

首个公开发布版本，面向重度多 AI 工具 macOS 用户打造的极简常驻侧边栏工作台。

### 核心亮点
- **120Hz Metal GPU 液态玻璃水滴**：纯 GPU 驱动的光学折射水滴，0% 闲置 CPU 占用，支持轻点、滑动选卡与全距离丝滑错峰切窗。
- **应用左侧栏 1:1 实时取色融合**：无阴影净窗 + 3D 主导色簇算法，自动贴合浅色/深色应用左侧栏真实底色；有后台任务时侧边栏整体不变色，仅在对应图标外缘亮克制琥珀环。
- **iPhone 桌面级长按拖动排序**：长按 0.3s 触感浮起、兄弟图标对称轻摇与实时弹簧让位，适配精简竖栏、展开栏与顶部横栏并支持边缘自动滚屏。
- **全场景分组收纳**：内置编程 Agent、对话与综合、AI 创作平台（Flova）、办公协作、网络代理（Clash Verge / CatBox 等）及内置 SwiftTerm CLI 终端。
- **启动零打扰 & 全部退出白名单**：重启默认仅展示侧边栏待命不自动拉起上次应用；一键全部退出自动保护 Clash 白名单不断网。
- **系统程序坞无损精简**：一键移出已接入应用的 Dock 固定图标，桌面只留一个入口，随时无损恢复。
```

---

## 3. 小红书 / 即刻 图文发布文案（配 `docs/images/01~04` 四张纯白底图）

**标题备选**：
1. 做了一个开源 macOS「AI 卡包」：120Hz 液态玻璃，一栏收光所有 AI 软件
2. 桌面堆了十几个 AI 图标？我用原生 Swift + Metal 写了个极简侧边栏开源了

**正文**：
平时同时开 Antigravity、Codex、Claude、MiniMax、Flova 还有各种 CLI 终端和代理工具，Dock 栏和桌面很快就被挤爆了。

于是用纯原生 Swift + Metal 写了一个免费开源的 macOS 工具 **AI 卡包（CardDeck）**，把所有 AI 桌面端、CLI 终端和代理软件统统收进一根 68pt 的极简侧边栏里：

- **120Hz 液态玻璃水滴**：点击或滑动切卡像水珠在玻璃上滑过，边缘带微弱凸面折射，闲置挂机 0.0% CPU。
- **1:1 自动匹配应用左侧栏颜色**：切到浅色软件就是纯净浅灰，切到深色终端立刻变曜石黑，视觉上完全融为一体。
- **iPhone 同款长按拖动排序**：长按图标 0.3 秒浮起、其他图标轻摇让位，顺手把最常用的挪到第一位。
- **后台任务微光 + 悬停状态卡**：有任务在跑时侧边栏绝不变色，只在图标边缘亮一圈克制的琥珀微光，悬停展开状态卡。
- **一键精简程序坞 + Clash 防断网白名单**：Dock 栏只留这一个入口；点左下角全部退出时自动跳过 Clash，不会误杀断网。
- **100% 纯本地开源**：无账号、无上传、无遥测，代码完全公开。

配图全部是纯白底简约功能演示，喜欢的朋友欢迎去 GitHub 点个 Star，也欢迎提 Issue 一起完善！

`#macOS效率工具` `#AI工具` `#开源项目` `#独立开发` `#极简桌面` `#SwiftUI`

---

## 4. V2EX / 技术社区发布文案

**标题**：`[开源] CardDeck（AI 卡包）：用原生 Swift + Metal 给 macOS 做的 120Hz 液态玻璃 AI 工作台`

**正文**：
因为日常要在多个 AI 桌面端（Antigravity / Codex / Claude / MiniMax / Flova 等）、CLI Agent（Claude Code / Codex CLI）和代理客户端之间高频切换，桌面窗口管理很割裂，于是写了一个纯原生 macOS 工具 **CardDeck**，现以 MIT 协议开源。

技术与交互细节：
1. **无套壳窗口托管**：基于 `AXUIElement` + `CGWindowList` 双向平滑跟随，不破坏第三方应用的原生圆角与标题栏；支持 `⌥` 点击快速双卡并排分屏。
2. **Metal 120Hz 液态玻璃水滴 + 0.0% 闲置 CPU**：所有常驻动画均用 CoreAnimation / Metal 离进程渲染，不在主线程空转 SwiftUI 动画。
3. **无阴影净窗主色取样**：通过 `ScreenCaptureKit`（可选权限，仅本地读取像素不留存）提取应用完整左侧栏 3D 主导色簇，实现 1:1 浅/深色自动融合。
4. **细节强迫症向**：iPhone 风格长按 0.3s 排序 + 边缘自动滚屏、重启默认待命不乱拉起旧窗口、一键全部退出内置 Clash 白名单防断网、无损备份精简系统 Dock。

GitHub 地址：`https://github.com/sansanye2026-blip/CardDeck`
欢迎体验和提 PR / Issue！

---

## 5. X (Twitter) 英文极简宣传推文

> Just open-sourced **CardDeck** — a native Swift + Metal macOS workspace rail that unifies all your AI desktop apps, CLI agents, creative tools & proxy clients into one clean 68pt bar.
>
> • 120Hz Metal Liquid Glass droplet & 0.0% idle CPU
> • Live 1:1 sidebar color sync (Light ↔ Dark)
> • iPhone-style long-press icon reordering
> • Split-screen, blur-in task HUD & Clash quit-whitelist
> • 100% local-first & MIT open source
>
> GitHub: `https://github.com/sansanye2026-blip/CardDeck`
