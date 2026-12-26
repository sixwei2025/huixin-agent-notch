<div align="center">

<img src="assets/showcase/hero-banner.jpg" width="100%" alt="汇芯灵动岛 · MacBook AI 监工条" />

# 汇芯灵动岛 · MacBook AI 监工条

### `huixin-agent-notch` — 把 MacBook 物理黑刘海，改造成多 AI 智能体实时指挥台

![Agent Skills Specification](https://img.shields.io/badge/Agent_Skills-Specification-C8102E?style=flat-square)
![Runtime](https://img.shields.io/badge/macOS_13+-Native_Swift_AppKit-18181B?style=flat-square)
![Guard](https://img.shields.io/badge/Click--Through-Zero_Electron-B45309?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-059669?style=flat-square)

> **版本**：`v1.0.0`（2026-12-26） ｜ **更新日志**：[CHANGELOG.md](CHANGELOG.md) ｜ **开源协议**：[MIT License](LICENSE) ｜ **灵感致谢**：[NOTICE.md](NOTICE.md)
>
> 🔴 **作者：袁六伟 · 台州汇芯**｜一人 AI 公司创业者，学员 7000+，客户 100+，覆盖近 20 个行业，得到 / 华为分享老师  
> 📮 更多 AI 工具实测与自动化实战，关注 **公众号 / 视频号：袁六伟**

[痛点对比](#一痛点对比为什么多开-ai-需要刘海监工条) · [新手一键安装](#新手安装把链接发给-ai) · [核心界面一览](#二核心交互与实测细节) · [四步架构拆解](#三四步实时监工架构与安全防线) · [关于作者与生态矩阵](#五关于作者与汇芯开源矩阵)

</div>

---

## 新手安装：把链接发给 AI

不用自己敲命令！打开 **Antigravity、WorkBuddy、Codex、Claude Code** 或其他支持读取仓库并执行本地命令的 AI 智能体，直接复制下面这段话发到对话框，让它全自动为你编译安装：

```text
帮我安装这个仓库里的技能：
https://github.com/sixwei2025/huixin-agent-notch
```

安装完成后，你可以直接问 AI：「**这个技能怎么用？帮我往刘海发一条测试审批提醒看看效果。**」

> 说明：安装 `SKILL.md` 协议文件与编译桌面应用 `~/Applications/HuixinAgentNotch.app` 是两步连贯动作，AI 会自动执行 `scripts/build_and_install.sh` 完成本地编译（需 macOS 13+ 及系统自带 Swift 工具链）。

### 开发者命令行安装

```bash
# 方式 A：通过 skills CLI 安装技能协议
npx skills add sixwei2025/huixin-agent-notch

# 方式 B：克隆仓库并一键编译启动原生 Mac 灵动岛应用
git clone https://github.com/sixwei2025/huixin-agent-notch.git
cd huixin-agent-notch
bash scripts/build_and_install.sh
```

---

## 一、痛点对比：为什么多开 AI 需要刘海监工条？

同时跑着 Claude Code、Codex、Antigravity 和视频渲染时，最容易踩的坑就是切回微信回两条消息，结果忘了终端卡在「等你点确认」，白白干等二十分钟。**汇芯灵动岛**把 MacBook 顶栏原本闲置的黑刘海变成实时状态灯，平时完全隐形不挡视线，有事瞬间弹卡响铃。

<img src="assets/showcase/comparison-card.jpg" width="100%" alt="传统痛点与汇芯灵动岛对比" />

| 核心维度 | 传统切屏 / Electron 浮窗 | 汇芯灵动岛（`huixin-agent-notch`） |
| :--- | :--- | :--- |
| **多开进度感知** | 频繁 `Cmd+Tab` 翻窗口，经常错过审批确认 | 顶部刘海绿灯脉动 + 审批琥珀灯弹卡响铃，一眼看全 |
| **多会话穿透监测** | 只能看到软件开着，不知道哪条对话跑完了 | 原生只读监测 Antigravity 活跃会话标题 + 标准 Hook 推送 |
| **内存与续航表现** | Electron 浮窗动辄 400MB~800MB，风扇发烫 | 纯原生 Swift / AppKit 编译，常驻内存约 55MB、CPU `< 1%` |
| **屏幕遮挡与权限** | 浮窗总挡菜单栏或标签页，且常索要辅助功能权限 | 动态点击穿透，收起时只贴合黑刘海，零辅助权限即可运行 |

---

## 二、核心交互与实测细节

<img src="assets/showcase/ui-showcase.jpg" width="100%" alt="汇芯灵动岛四大交互细节展示" />

### 一句话常用玩法

| 你对 AI 说的话 / 触发动作 | 灵动岛自动完成的动作 |
| :--- | :--- |
| 鼠标移到屏幕顶部物理刘海悬停 | 丝滑展开深黑磨砂监工面板，按「待确认 → 运行中 → 刚完成 → 待命」排序 |
| 点击面板内任一 AI 卡片 | 立即唤醒并切换到对应窗口，省去层层找窗口 |
| 点击底部「测试审批提醒」 | 立即演示琥珀色顶部弹卡 + 清脆 `Glass` 提示音 |
| 点击底部「复制钩子」 | 复制可直接贴进 `~/.claude/settings.json` 的 Claude Code 联动配置 |
| Shell 脚本推送自定义进度 | 执行 `~/.huixin-agent-notch/notify.sh "渲染引擎" done "成片已输出"` |

---

## 三、四步实时监工架构与安全防线

<img src="assets/showcase/pipeline-architecture.jpg" width="100%" alt="汇芯灵动岛四步架构图" />

| 步骤 | 模块 | 核心动作 | 自动安全校验 |
| :---: | :--- | :--- | :--- |
| **01** | 硬件刘海几何对齐 | 读取 `NSScreen.safeAreaInsets` 与左右辅助区坐标，精确居中贴合摄像头刘海（无刘海屏自动变灵动胶囊） | 顶栏 0px 贴合，收起态完全点击穿透 |
| **02** | 双通道实时扫描 | 后台低耗扫描 Claude Code / Codex / Cursor / WorkBuddy / FFmpeg，同时只读监测 Antigravity 多会话与 JSON 钩子目录 | 严格 `SQLITE_OPEN_READONLY`，绝不写入宿主数据 |
| **03** | 状态跃迁弹卡 | 任务从「运行中」切换为「待确认」或「刚完成」时，弹出 60fps 灵动提示条并播放区分音效 | 支持菜单栏/面板一键静音与固定展开 |
| **04** | 非抢焦窗口直达 | 采用 `.nonactivatingPanel` 非抢焦面板，悬停查看不打断当前打字；点击卡片才主动激活目标软件 | 零云端请求、零隐私上报、配置全透明 |

---

## 四、目录结构、配置与诚实边界

```text
huixin-agent-notch/
├── README.md                              # 项目详情页（含新手 AI 直装指南）
├── SKILL.md                               # Agent Skills 规范技能协议
├── LICENSE                                # MIT 开源协议
├── NOTICE.md                              # 致谢与灵感原作者声明
├── CHANGELOG.md                           # 版本变更记录
├── config.example.json                    # 自定义配置模板
├── assets/
│   ├── AppIcon.icns                       # 定制 Retina 应用图标
│   └── showcase/                          # 1600px 高清视觉展示素材
├── scripts/
│   ├── build_and_install.sh               # 一键编译并安装至 ~/Applications/
│   ├── notify.sh                          # 命令行状态推送助手
│   └── uninstall.sh                       # 一键干净卸载脚本
└── src/
    └── HuixinAgentNotch.swift             # 纯原生 Swift / SwiftUI 完整源码
```

- **自定义配置**：首次启动会自动在 `~/.config/huixin-agent-notch/config.json` 生成配置（参考 [config.example.json](config.example.json)），可自定义顶栏标题、是否开启提示音、额外本地快捷入口等。
- **诚实边界**：仅支持 macOS 13 及以上系统；无物理刘海的 Mac 或外接显示器会自动降级为顶栏居中胶囊模式。

### 致谢与致敬

本项目全部代码均由我们独立从零编写并以 **MIT License** 开源。在「把 MacBook 刘海改造成 AI 智能体指挥台」的产品灵感上，真诚致敬 [**CodeIsland**](https://github.com/wxtsky/CodeIsland)（`wxtsky`）、[**MioIsland**](https://github.com/MioMioOS/MioIsland)（`MioMioOS`）与 [**Vibe Notch**](https://github.com/farouqaldori/vibe-notch)（`farouqaldori`）等优秀开源先行者。详见 [NOTICE.md](NOTICE.md)。

---

## 五、关于作者与汇芯开源矩阵

我是 **袁六伟**，台州汇芯创始人，得到 / 华为分享老师，多家企业的 AI 落地顾问；累计带出实战学员 **7000+**，服务企业商单客户 **100+**（覆盖近 **20** 个行业）。欢迎关注 **微信公众号 / 视频号：袁六伟**。

| 开源仓库 | 核心定位 | 协议 |
| :--- | :--- | :---: |
| [`huixin-agent-notch`](https://github.com/sixwei2025/huixin-agent-notch) | **汇芯灵动岛**：MacBook 物理刘海多 AI 智能体实时监工条（本仓库） | MIT |
| [`huixin-voice-ink`](https://github.com/sixwei2025/huixin-voice-ink) | **汇芯口述**：按住说话离线 AI 语音听写 + 自动去口癖与热词纠偏 | MIT |
| [`huixin-port-hunter`](https://github.com/sixwei2025/huixin-port-hunter) | **汇芯进程猎手**：红黄绿三色 AI 幽灵进程与遗忘端口清理卫士 | MIT |
| [`huixin-desk-studio`](https://github.com/sixwei2025/huixin-desk-studio) | **汇芯桌面工坊**：一键桌面分类归档 + 晨曦山海壁纸与落日专注球 | MIT |
| [`huixin-disk-cleaner`](https://github.com/sixwei2025/huixin-disk-cleaner) | **汇芯磁盘清理**：面向 AI 与视频创作者的三色分级硬盘治理工具 | MIT |
| [`huixin-skills-manager`](https://github.com/sixwei2025/huixin-skills-manager) | **汇芯技能管家**：本地多平台 Agent Skills 统一管理与同步中枢 | MIT |
| [`local-video-hub`](https://github.com/sixwei2025/local-video-hub) | **本地短视频中心**：多 AI 员工交片归档与选题查重管理台 | MIT |
