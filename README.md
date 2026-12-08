<p align="center">
  <img src="docs/banner.svg" alt="QuickReply — Menu bar quick phrases for macOS" width="100%">
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift 5.9+" src="https://img.shields.io/badge/Swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white">
  <img alt="License MIT" src="https://img.shields.io/badge/License-MIT-34D399?style=flat-square">
  <img alt="Tests" src="https://img.shields.io/badge/Tests-Swift%20Testing-60A5FA?style=flat-square">
</p>

<p align="center">
  <b>点一下菜单栏，或按 ⌃⌥Space，常用短语直接落入当前输入框。</b><br>
  面向客服、运营、行政等高频重复输入场景的 macOS 菜单栏小工具。
</p>

---

## 简介

QuickReply 常驻菜单栏，记录你的常用短语（问候语、地址、话术、签名、模板……）。需要时唤起搜索浮层，选中即**填入当前焦点所在的输入框**——无论是微信、邮件客户端、浏览器还是任何 App，都不用来回复制粘贴。

- 纯原生：Swift + SwiftUI / AppKit，轻量、启动快、无 Electron 开销
- 非激活式浮层：弹出时不抢走原 App 的输入焦点
- 数据全部留在本地，无账号、无网络请求

## 功能特性

### 一点即填
- 菜单栏 **左键** 打开搜索浮层，**右键** 打开管理菜单
- 全局热键 **⌃⌥Space** 随处唤起（可自定义，见设置；避开 Finder 占用的 ⌥⌘Space）
- ↑↓ 选择、↵ 填入、esc 关闭；尊重输入法状态，中文输入中不误触
- 可选「填入后自动回车」，一步完成发送（适合聊天工具）

### 聪明的搜索
- 中文、英文、数字直接匹配
- **全拼与首字母**：输入 `nihao` 或 `nh` 都能找到「您好」
- 结果按 标题 > 内容 > 分组 > 拼音 的相关度排序，收藏置顶

### 短语管理
- 分组、收藏、拖拽排序、一键创建副本
- 编辑内容即时自动保存，关闭窗口也不会丢草稿
- 导入：JSON（完整备份）、Excel（`.xlsx`，兼容「快捷短语 / iPhrase」导出）或 纯文本（每行一条，快速录入）；导出：JSON
- 重复导入自动跳过相同短语（标题 + 内容 + 分组），不会越导越多
- 内置示例短语，首次启动即可体验

### 变量模板
在短语内容里写 `{date}`、`{clipboard}` 等占位符，填入时自动展开：

| 变量 | 展开为 |
| --- | --- |
| `{date}` | 当天日期（如 2026年12月8日） |
| `{time}` | 当前时间 |
| `{datetime}` | 日期 + 时间 |
| `{clipboard}` | 当前剪贴板文字 |
| `{自定义名}` | 弹出表单让你现场填写 |

### 剪贴板历史
- 自动记录最近 50 条剪贴板文字
- 浮层切到「剪贴板」分组，一键把历史内容回填到输入框

### 体贴的细节
- 填入后**自动还原剪贴板**，不污染你原来的复制内容（延时与开关可在设置中调整）
- 浮层里右键结果即可收藏，或直接跳到管理窗口继续编辑
- 状态栏右键菜单可直达数据文件夹、设置与关于
- 登录时自动启动（SMAppService）
- 无 Dock 图标，安静地待在菜单栏

## 快速开始

**要求**：macOS 14 Sonoma 及以上；构建需要 Xcode 或 Xcode Command Line Tools（Swift 5.9+）。

### 常用构建命令

| 场景 | 命令 | 产物 |
| --- | --- | --- |
| 开发版（功能测试） | `./build.sh debug` | `build/QuickReply.app`（debug 配置，断言开启，便于排查问题） |
| 生产版（安装包） | `./Scripts/package.sh` | `dist/QuickReply-<版本>.dmg`（release 配置 + 自签名证书） |

```bash
git clone https://github.com/cacr92/QuickReply.git
cd QuickReply

# 开发版：编译 debug 配置并打包成可运行的 .app，用于功能测试
./build.sh debug
open build/QuickReply.app

# 生产版：编译 release 配置并生成 DMG 安装包
./Scripts/package.sh
open dist   # 双击挂载 DMG，将 QuickReply 拖入“应用程序”
```

启动后菜单栏出现气泡图标。**首次使用**：

1. **左键**图标 → 搜索浮层；选中短语回车，第一次会提示授予 **辅助功能权限**（系统设置 → 隐私与安全性 → 辅助功能 → 勾选 QuickReply）。模拟 ⌘V 需要它，授权后立即生效。
2. **右键**图标 → 管理短语 / 设置 / 退出。
3. 在任意 App 的输入框里按 **⌃⌥Space** 试试。

> 也可以只用 `swift build` 开发调试；`./build.sh` 会把产物打成 `build/QuickReply.app` 并用固定自签名证书签名（首次构建前先运行一次 `./Scripts/setup-signing.sh` 创建证书）。

## 使用说明

### 交互一览

| 操作 | 效果 |
| --- | --- |
| 左键菜单栏图标 / ⌃⌥Space | 唤起搜索浮层 |
| 右键菜单栏图标 | 搜索浮层 / 管理 / 设置 / 数据文件夹 / 关于 |
| 输入文字 | 实时搜索（中文 / 拼音 / 首字母） |
| ↑ ↓ | 移动选中项 |
| ↵ | 填入当前选中项并关闭浮层 |
| ⌘1 – ⌘9 | 直接填入第 1–9 条结果 |
| ⌘↵ | 填入但不自动回车（覆盖单条短语的设置） |
| esc | 先清空搜索 / 重置筛选，再按一次关闭浮层 |
| 右键结果 | 收藏 / 取消收藏、跳到管理编辑；剪贴板条目可删除或清空 |
| 点击别处 | 关闭浮层 |

### 管理窗口快捷键

| 操作 | 效果 |
| --- | --- |
| ⌘N | 新建短语 |
| ⌘D | 创建当前短语的副本 |
| ⌘, | 打开设置 |
| Delete | 删除选中短语（会先确认） |

### 从 Excel 导入

管理窗口 → 导入按钮 → 选择 `.xlsx` 文件。兼容「快捷短语 / iPhrase」的导出格式：

- 首行表头为 **分类 / 标题 / 内容**（`category / title / content` 也可），列顺序不限
- 没有表头时按 **A = 分类、B = 标题、C = 内容** 读取
- 内容为空的行会跳过；标题可留空
- 相同「标题 + 内容 + 分组」的短语只导入一次，重复导入同一份表格不会产生副本

### 自定义热键

设置 → 全局快捷键，二选一：

- **快捷键**：点击录制框，按下新的组合键即可。热键基于 [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)，无需额外权限。
- **双击修饰键**：在 ⌃ / ⌥ / ⇧ / ⌘ 中选一个，在任意应用里快速连按两次即可唤起。该模式通过监听全局按键实现，需要辅助功能权限（与填入功能相同）。

### 填入行为设置

- **填入后回车**：全局默认开关；每条短语也可单独指定
- **还原剪贴板**：开关 + 还原延时（默认 0.25s，太短可能在慢速 App 中丢失粘贴）

## 数据与隐私

- 所有短语保存在本地：`~/Library/Application Support/com.cacr92.quickreply/phrases.json`
- 原子写入；文件损坏时自动备份为 `phrases.json.corrupt` 并重建示例数据，不会静默丢数据
- 不联网、不上传、无遥测

## 开发

### 工程结构

```
Sources/
├── QuickReplyCore/            # 纯逻辑，可独立单测
│   ├── Models/Phrase.swift
│   └── Services/              # PhraseStore · TemplateEngine · FuzzySearch · PasteboardBackup · ExcelImporter
├── QuickReply/                # 可执行目标（AppKit/SwiftUI 组装层）
│   ├── App/                   # main · AppDelegate · Coordinator · SettingsStore · HotKeys
│   ├── MenuBar/               # StatusBarController · PanelController · FloatingPanel
│   ├── Features/              # Peek（搜索浮层）· Manager（管理窗口）· Settings
│   └── Services/              # PasteService · ClipboardHistory
└── Tests/
    ├── QuickReplyCoreTests/   # 核心逻辑测试
    └── QuickReplyAppTests/    # ViewModel / 服务测试 + 共享 fixtures
```

设计原则：业务逻辑放在 `QuickReplyCore` 或 ViewModel（依赖可注入），View 只做展示与系统弹窗，保证核心行为都能被测试覆盖。

### 常用命令

```bash
swift build                                    # 编译
swift format lint --recursive Sources Tests    # 格式 / 静态检查（Apple 官方 swift format）
swift test                                     # 运行全部测试（Swift Testing）
./build.sh debug                               # 开发版 .app（debug 配置）→ build/QuickReply.app
./build.sh                                     # release 版 .app → build/QuickReply.app
./Scripts/package.sh                           # 生产安装包 → dist/QuickReply-<版本>.dmg
```

### 测试

测试使用 **Swift Testing**（`@Test` / `#expect` / `#require`），覆盖：

- 短语存储：CRUD、排序、导入导出、去重、损坏文件恢复
- Excel 导入：表头识别、无表头回退、多行内容、跳过空行、拒绝非 xlsx 文件
- 模板引擎：内置变量、自定义变量
- 搜索：中文、拼音、首字母、相关度排序
- 剪贴板历史与备份还原
- Peek / Manager ViewModel 的完整交互路径（含快捷填入、收藏、自动保存、创建副本）
- **内存释放**：Timer、事件监听、状态栏项等资源宿主对象的「释放即销毁」测试，防止循环引用与系统侧滞留

测试全部使用隔离环境（临时目录、独立 UserDefaults suite、私有 NSPasteboard），不会触碰真实数据。

### 技术要点

- **填入机制**：备份剪贴板 → 写入短语 → `CGEvent` 模拟 ⌘V → 延时还原。这是 macOS 上跨 App 填入最可靠的方式，代价是需要辅助功能权限。
- **浮层不抢焦点**：`.nonactivatingPanel` 面板，隐藏后才投递按键，确保按键落入原 App 的输入框。
- **拼音搜索**：`CFStringTransform` 转拉丁并去声调，再做子序列匹配。
- **Excel 导入**：[CoreXLSX](https://github.com/CoreOffice/CoreXLSX) 解析 `.xlsx`，按表头把「分类 / 标题 / 内容」映射到任意列；无表头时回退到 A / B / C。

## FAQ

**点了短语没有反应？**
多半是没给辅助功能权限。打开 系统设置 → 隐私与安全性 → 辅助功能，勾选 QuickReply。如果列表里没有它，先在设置窗口点「请求权限」按钮触发系统弹窗。

**重新构建后填入失效了？**
本项目使用固定的自签名证书签名，TCC 授权锚定证书，重建后仍然有效。若从旧版 ad-hoc 签名切换过来（或换了签名证书），先在终端执行 `tccutil reset All com.cacr92.quickreply` 清除旧记录，再打开 QuickReply 设置点「请求权限」重新授权一次即可；正式分发请使用 Developer ID 签名并公证。
若系统里 QuickReply 开关已打开但仍提示未授权，同样是旧 cdhash 记录残留，按上面的 `tccutil reset` 流程处理。

**⌥⌘Space 打不开浮层？**
macOS 自带的“搜索这台 Mac”也占用 ⌥⌘Space，所以默认热键改成了 **⌃⌥Space**。若仍被别的软件占用，在 设置 → 全局快捷键 中换一个组合键。注意：KeyboardShortcuts 不检测冲突，换了之后若无反应，换一个更冷门的组合。

**「登录时启动」无效？**
开发期的自签名证书可能导致 SMAppService 注册失败，正式签名后正常。

**支持 Intel Mac 吗？**
支持。通用二进制请在有 Intel 目标的环境下自行构建。

## License

[MIT](LICENSE)

<p align="center"><sub>QuickReply — 把重复输入，压缩成一次点击。</sub></p>
