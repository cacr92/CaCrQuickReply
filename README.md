<p align="center">
  <img src="docs/banner.svg" alt="CaCrQuickReply — Menu bar quick phrases for macOS" width="100%">
</p>

<p align="center">
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift 6.4+" src="https://img.shields.io/badge/Swift-6.4%2B-F05138?style=flat-square&logo=swift&logoColor=white">
  <img alt="License GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-blue?style=flat-square">
  <img alt="Tests" src="https://img.shields.io/badge/Tests-Swift%20Testing-60A5FA?style=flat-square">
</p>

<p align="center">
  <b>点一下菜单栏，或按 ⌃⌥Space，常用短语直接落入当前输入框。</b><br>
  面向客服、运营、行政等高频重复输入场景的 macOS 菜单栏小工具。
</p>

---

## 简介

CaCrQuickReply 常驻菜单栏，记录你的常用短语（问候语、地址、话术、签名、模板……）。需要时唤起搜索浮层，选中即**填入当前焦点所在的输入框**——无论是微信、邮件客户端、浏览器还是任何 App，都不用来回复制粘贴。

- 纯原生：Swift + SwiftUI / AppKit，轻量、启动快、无 Electron 开销
- 非激活式浮层：弹出时不抢走原 App 的输入焦点
- 短语保存在本机，日常搜索和填入无需联网或注册账号

## 功能特性

### 一点即填
- 菜单栏 **左键** 打开搜索浮层，**右键** 打开管理菜单
- 全局热键 **⌃⌥Space** 随处唤起，也可改为双击修饰键（见设置；避开 Finder 占用的 ⌘⌥Space）
- 浮层可固定在菜单栏下方，或跟随鼠标指针（多显示器友好）
- ↑↓ 选择、↵ 填入、esc 关闭；尊重输入法状态，中文输入中不误触
- 悬停可预览短语或剪贴板文字的前 220 个字符，超出部分用省略号标记。预览长度不影响填入内容
- 可选「填入后自动回车」，一步完成发送（适合聊天工具）
- 状态栏右键菜单的「常用短语」按分组列出短语，点击直接填入

### 聪明的搜索
- 中文、英文、数字可直接匹配标题、正文和分组，每个字段最多检索前 16,384 个字符
- **全拼与首字母**匹配标题和正文各自的前 200 个字符。例如输入 `nihao` 或 `nh` 都能找到「你好」
- 浮层搜索按标题、正文、分组、拼音的优先级排序。同分时优先显示收藏和最近使用的短语。「最近」筛选按使用时间排序
- 可按「全部」「收藏」「最近」「未分组」或已有分组筛选，也可切换到「剪贴板」查看历史记录

### 短语管理
- 支持收藏、拖拽排序和创建副本。分组菜单列出短语库中已有的分组，可新增、重命名、删除或合并分组
- 按手动顺序、最近使用、使用次数或标题排序
- 批量选择后收藏、移动分组或删除；单条删除后可撤销
- 编辑内容即时自动保存，关闭窗口也不会丢草稿
- 导入：JSON（完整备份）、Excel（`.xlsx`，兼容「快捷短语 / iPhrase」导出）、纯文本（每行一条）或剪贴板（保留富文本 / 图片）
- 导出：全部或仅当前筛选结果
- JSON 按短语 UUID 去重，已存在的标识会跳过。Excel 和纯文本按标题、正文和分组去重，忽略标题和分组两端的空白。纯文本按行去除首尾空白并跳过空行
- 每条短语可录制独立的全局快捷键，常用话术一键直达
- 内置示例短语，首次启动即可体验；首次运行有简短引导

### 截图与标注
- 菜单栏右键「截图…」或全局热键 **⌃⌥X**（可在设置中修改）框选区域截图
- **启动截图或长截图时会立即清空当前剪贴板**，取消截图或只保存文件也不会恢复原内容。已记录的剪贴板历史仍会保留
- 鼠标移到窗口上会自动高亮并推荐指针下的窗格/列表/控件区域（借助辅助功能权限；未授权或无可用 AX 树时推荐整个窗口），按住 **⌥** 强制选择整个窗口；单击即选中并显示快捷标注栏，无需拖动
- 打开截图浮层时立即冻结屏幕内容：预览、复制与标注编辑都复用同一帧全屏快照（捕获时排除浮层自身窗口），窗口后续变化不会改变选区内容
- 选区与工具条使用高对比双色边框。在「设置 → 外观与浮层」中切换应用主题（跟随系统 / 浅色 / 深色），主窗口、搜索浮层、设置页与截图界面同步生效
- 框选后可拖动选区或边缘控制点调整范围，回车 / 双击确认，Esc 或**鼠标右键**取消
- 框选后选区下方出现快捷标注栏：矩形、箭头、文字、马赛克、高亮与常用颜色、线宽（细 / 中 / 粗 / 特粗），**一键「复制」直接写入剪贴板**，也可进入完整标注编辑器；屏幕下方没有空间时贴在选区底部，可拖动工具条挪开以免挡住选区
- 选区就绪后按 **L** 进入长截图，在框内缓慢向下滚动。边框始终标出截取范围。滚过头时可向上滚回，控制窗显示的高度会随之缩短，最少保留最初框选的一屏。到达目标位置后点击「完成」即可检查和标注长图
- 完整标注编辑器：矩形、椭圆、箭头、直线、画笔、文字、马赛克、聚光灯、高亮，支持颜色、线宽、撤销/重做
- 标注编辑器提供「复制」（⌘C，PNG 写入剪贴板）与「保存」（⌘S，另存为 PNG 文件），Esc 关闭
- 从「长截图…」菜单进入时，框选可滚动区域后按回车或双击选区开始
- 截图需要屏幕录制权限，首次使用会引导到系统设置

### 变量模板
在短语内容里写 `{date}`、`{clipboard}` 等占位符，填入时自动展开：

| 变量 | 展开为 |
| --- | --- |
| `{date}` | 当天日期（如 2026-12-08） |
| `{date:yyyy年M月d日}` | 自定义格式的日期 |
| `{time}` / `{time:HH-mm}` | 当前时间（可自定义格式） |
| `{datetime}` | 日期 + 时间 |
| `{clipboard}` | 当前剪贴板文字 |
| `{自定义名}` | 弹出表单让你现场填写 |
| `{自定义名=默认值}` | 带默认值的填写项 |

表单会记住每条短语上次填写的值；`{name=默认值}` 作为首次使用的默认值。

### 剪贴板历史
- 自动记录最近 50 条剪贴板文字，仅存于内存，退出应用即清空
- 浮层切到「剪贴板」分组，一键把历史内容回填到输入框
- 右键剪贴板条目即可「保存为短语」，或删除、清空历史
- 跳过标记为隐藏、临时或自动生成的内容，以及 UTF-8 编码超过 1,000,000 字节的文字。可在设置中暂停记录

### 系统集成
- **服务菜单**：在任意 App 中选中文字 → 右键 → 服务 → 保存到 CaCrQuickReply，直接生成短语（若菜单里没有，先在「系统设置 → 键盘 → 键盘快捷键 → 服务」中勾选）
- **URL Scheme**：供快捷指令、脚本或其他 App 调用
  - `quickreply://fill?id=<短语 UUID>` 默认关闭。启用「设置 → 填入行为 → 允许通过 URL 填入短语」后，能打开此 URL 的程序都可向当前输入框填入指定短语
  - `quickreply://search?q=<关键词>` 打开浮层并带入搜索词（`q` 可省略）
  - UUID 可在导出的 JSON 中找到；填入仍会展开模板变量并需要辅助功能权限

### 体贴的细节
- 填入时先展开模板，再清空当前剪贴板并写入短语，原内容不会还原。粘贴前会复核目标应用和剪贴板版本，避免切换应用后误填
- 浮层里右键结果即可收藏，或直接跳到管理窗口继续编辑
- 状态栏右键菜单可直达常用短语、数据文件夹、设置与关于
- 首次启动引导 + 辅助功能授权检查，未授权时明确提示而不是静默失败
- 菜单「检查更新…」通过 Sparkle 检查 GitHub Releases 上的新版本
- 登录时自动启动（SMAppService）
- 无 Dock 图标，安静地待在菜单栏

## 快速开始

**系统要求**为搭载 Apple 芯片的 Mac（ARM64，`arm64`），运行 macOS 15 及以上版本。构建需要 Xcode 或 Xcode Command Line Tools（Swift 6.4+）。

### 常用构建命令

| 场景 | 命令 | 产物 |
| --- | --- | --- |
| 开发版（功能测试） | `./build.sh debug` | `build/CaCrQuickReply.app`（debug 配置，断言开启，便于排查问题） |
| 生产版（安装包） | `./Scripts/package.sh` | `dist/CaCrQuickReply-<版本>-macOS-arm64.dmg` 和 `dist/CaCrQuickReply-<版本>-macOS-arm64.zip`（Sparkle 更新包） |

```bash
git clone https://github.com/cacr92/CaCrQuickReply.git
cd CaCrQuickReply

# 开发版：编译 debug 配置并打包成可运行的 .app，用于功能测试
./build.sh debug
open build/CaCrQuickReply.app

# 生产版：编译 release 配置并生成 DMG 安装包
./Scripts/package.sh
open dist   # 双击挂载 DMG，将 CaCrQuickReply 拖入“应用程序”
```

启动后菜单栏出现气泡图标。**首次使用**：

1. **左键**图标 → 搜索浮层；选中短语回车，第一次会提示授予 **辅助功能权限**（系统设置 → 隐私与安全性 → 辅助功能 → 勾选 CaCrQuickReply）。模拟 ⌘V 需要它，授权后立即生效。
2. **右键**图标 → 管理短语 / 设置 / 退出。
3. 在任意 App 的输入框里按 **⌃⌥Space** 试试。
4. 右键菜单「截图…」首次使用会提示授予 **屏幕录制权限**（系统设置 → 隐私与安全性 → 屏幕录制），授权后重启 CaCrQuickReply 生效。

首次在本机构建应用前，运行一次 `./Scripts/setup-signing.sh` 创建固定自签名证书。`./build.sh` 将应用签名并保存到 `build/CaCrQuickReply.app`。

本机安装了 `cacr-build` 时，检查、应用构建和打包入口会自动排队。打包和内部的 Release 构建共用一次调度，复用本工作树的 SwiftPM 编译目录和依赖缓存。只编译时使用 `cacr-build run -- swift build`。没有调度器的 CI 环境沿用 SwiftPM 默认目录。两种环境都通过 `swift build --show-bin-path` 定位主程序、资源包和 Sparkle。

## 使用说明

### 交互一览

| 操作 | 效果 |
| --- | --- |
| 左键菜单栏图标 / ⌃⌥Space / 双击修饰键 | 唤起搜索浮层 |
| 右键菜单栏图标 | 常用短语 / 搜索浮层 / 管理 / 设置 / 数据文件夹 / 关于 |
| 输入文字 | 实时搜索（中文 / 拼音 / 首字母） |
| ↑ ↓ | 移动选中项 |
| ↵ | 填入当前选中项并关闭浮层 |
| ⌘1 – ⌘9 | 直接填入第 1–9 条结果 |
| ⌘↵ | 填入但不自动回车（覆盖单条短语的设置） |
| esc | 先清空搜索 / 重置筛选，再按一次关闭浮层 |
| 右键结果 | 收藏 / 取消收藏、跳到管理编辑；剪贴板条目可保存为短语、删除或清空 |
| 点击别处 | 关闭浮层 |
| 系统「服务」菜单 | 把选中文字保存为短语 |
| ⌃⌥X（可自定义）/ 右键菜单「截图…」 | 框选截图，快捷标注或复制 |
| 右键菜单「长截图…」 | 框选区域后滚动，拼接长图 |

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
- **剪贴板**：填入时清除原剪贴板并写入短语，不备份、不还原旧剪贴板内容
- 在「设置 → 外观与浮层 → 打开位置」选择「菜单栏图标下方」或「鼠标指针附近」。搜索浮层的高度随结果数量调整，分组超过三行时可以单独滚动筛选区。
- **剪贴板历史**：可暂停记录；隐藏 / 临时类型的内容不会被记录

## 数据与隐私

- 所有短语保存在本地：`~/Library/Application Support/com.cacr92.quickreply/phrases.json`
- 原子写入；每日自动备份到同目录 `Backups/phrases-YYYY-MM-DD.json`，保留最近 7 份
- 文件内容损坏时，先将原文件移到同目录的 `phrases.json.corrupt-yyyyMMdd-HHmmss`，重名时追加序号。备份成功后重建示例数据。原文件读取失败或无法备份时进入只读保护，保留原文件并提示原因
- 剪贴板历史只存于内存，退出即清空；密码管理器标记的隐藏内容不记录
- Sparkle 会联网读取 GitHub Releases 的 `appcast.xml`，安装更新时还会下载更新包。更新流程不会上传短语库或剪贴板历史

## 开发

### 工程结构

```
Sources/
├── QuickReplyCore/            # 纯逻辑，可独立单测
│   ├── Models/Phrase.swift
│   └── Services/              # PhraseStore · TemplateEngine · FuzzySearch · PasteboardTransaction · ExcelImporter
├── QuickReply/                # 可执行目标（AppKit/SwiftUI 组装层）
│   ├── App/                   # main · AppDelegate · Coordinator · QuickReplyURL · SettingsStore · HotKeys
│   ├── MenuBar/               # StatusBarController · PanelController · FloatingPanel
│   ├── Features/              # Peek（搜索浮层）· Manager（管理窗口）· Settings · Onboarding
│   ├── Services/              # PasteService · ClipboardHistory
│   └── Screenshot/            # 选区浮层 · 标注编辑器 · 长截图 HUD · 截图流程编排
│       ├── Capture/           # 项目内截图引擎（ScreenCaptureKit · 选区几何 · 窗口推荐 · 快捷标注栏 · 滚动拼接）
│       └── Annotation/        # 项目内标注对象模型与渲染器
├── Tests/
│   ├── QuickReplyCoreTests/   # 核心逻辑测试
│   └── QuickReplyAppTests/    # ViewModel / 服务 / 离屏渲染 / 内存测试
└── UITests/                   # 共享 macOS 测试机内的 XCUITest 与 XcodeGen 工程描述
```

设计原则：业务逻辑放在 `QuickReplyCore` 或 ViewModel（依赖可注入），View 只做展示与系统弹窗，保证核心行为都能被测试覆盖。

### 常用命令

```bash
cacr-build run -- swift build                  # 本机只编译
swift format lint --strict --recursive Sources Tests UITests   # 严格格式检查
cacr-build run -- swift test                   # 运行全部单元 / 集成 / 端到端 / 离屏渲染测试（Swift Testing）
brew install xcodegen                          # 一次性安装 UI 测试工程生成器（必需）
./Scripts/check.sh --coverage                  # 格式、构建、Swift Testing、行覆盖率（至少 65%）
./Scripts/ui-test.sh --setup                   # 首次准备共享 macOS 测试机
./Scripts/ui-test.sh --list                    # 只查看 UI 测试清单
./Scripts/ui-test.sh                           # 全量 XCUITest，仅在共享测试机中运行
./Scripts/test-all.sh                          # 先运行本机覆盖率检查，再执行全部虚拟机测试
./Scripts/ui-test.sh testPeekFavoriteFilterShowsFavoritesOnly   # 只跑指定用例（开发迭代用；不传参跑全量）
./build.sh debug                               # 开发版 .app（debug 配置）→ build/CaCrQuickReply.app
./build.sh                                     # release 版 .app → build/CaCrQuickReply.app
./Scripts/package.sh                           # 生产安装包 → dist/CaCrQuickReply-<版本>-macOS-arm64.dmg 和 .zip
```

### 测试

日常检查用 `./Scripts/check.sh`。包括真实窗口交互的完整验收用 `./Scripts/test-all.sh`。两条命令都允许你继续使用鼠标、键盘和剪贴板。

| 测试范围 | 执行环境 | 验证方式 |
| --- | --- | --- |
| 业务与集成 | 本机 Swift Testing | 临时文件、独立偏好设置和私有剪贴板，覆盖短语管理、导入导出、模板、搜索、历史、设置、截图与标注 |
| 操作流程与按键 | 本机 Swift Testing | 将离屏事件直接传给浮层，推进虚拟时间，检查选择、模板展开和私有剪贴板内容。模拟投递 ⌘V 成功后核对使用次数，再按设置和目标验证回车 |
| 视图与内存 | 本机 Swift Testing | `NSHostingView` 在不可见窗口布局、绘制并比较像素，`MemoryTests` 检查对象释放 |
| 真实界面 | 后台 macOS 虚拟机内 XCUITest | 在独立桌面驱动测试版 App，验证状态栏、浮层、原生文本框接收短语、管理、拖拽、设置、权限引导和截图交互 |

#### 诊断与性能测量

`./Scripts/check.sh --diagnostic all` 串行执行下表中的常规诊断。只跑一项时把 `all` 换为该模式。静态检查另需 SwiftLint、ShellCheck 和 actionlint，可用 `brew install swiftlint shellcheck actionlint` 安装。诊断使用锁定的 SwiftPM 依赖，保留原有构建调度和数据隔离。

| 模式 | 检查内容 | 实际范围 |
| --- | --- | --- |
| `static` | 格式、SwiftLint、ShellCheck、actionlint、plist、依赖和调度器 | 自有代码、脚本及工作流 |
| `asan` / `tsan` | 分别运行 Address Sanitizer 和 Thread Sanitizer，核对链接的运行库 | 每项均运行全部 Swift Testing |
| `actors` | actor 隔离与独占访问 | 全部 Swift Testing |
| `malloc` | Malloc Scribble、PreScribble、Guard Edges | 全部 Swift Testing |
| `zombies` | Objective-C 已释放对象访问 | 菜单与内存释放测试 |
| `guard-malloc` / `leaks` | 分页保护和进程退出泄漏 | 独立运行 Core 查询测试 |
| `performance` | Release 搜索与模板展开 | 每次查询 1,000 条合成短语或展开 200 个占位符，预热后采样 30 次，输出纳秒中位数与 P95 |

性能基准由独立的 `QuickReplyBenchmarks` 可执行目标直接调用 QuickReplyCore，校验原生 arm64 架构和运行库。应用打包只构建 `QuickReply` 产品，基准程序不随应用分发。

另有两个单独运行的入口。`./Scripts/check.sh --diagnostic strict` 检查完整并发约束，保留 Swift 5 语言模式。`./Scripts/check.sh --diagnostic profile` 使用 Instruments Time Profiler 记录隔离的性能用例。采样最多运行 25 秒，无有效基准输出时检查失败。终端会打印本次日志或分析记录位置。比较性能时用相同机器、工具链和负载下的 `performance` 结果，诊断插桩和采样记录只用于定位原因。

本地检查可按需分别运行 ASan、TSan、actor 检查与 Release 性能用例。真实窗口仍由 `./Scripts/test-all.sh` 验收，宿主机构建在投递前核对 Xcode 主线程检查和线程性能检查。GitHub 工作流不重复这些测试和质量检查。参见 [Apple 运行时检查说明](https://developer.apple.com/documentation/xcode/diagnosing-memory-thread-and-crash-issues-early) 和 [线程性能检查说明](https://developer.apple.com/documentation/xcode/diagnosing-performance-issues-early)。

#### 跨项目共享的测试环境

在 Apple 芯片 Mac 上使用 Xcode 27、XcodeGen、系统 Python 3 和 uv。`./Scripts/ui-test.sh --setup` 会下载并校验共享 Tart 工具，准备固定摘要的 macOS 与 Xcode 27.3 镜像，并用 uv 在共享工具目录创建独立的 Python 3.12 环境，安装 vncdotool 2.0.0。首次下载约 70 GB，需为虚拟磁盘和构建缓存预留额外空间。位置固定为 `~/Library/Application Support/macOS-TestVM`，旧环境变量 `MACOS_TEST_VM_HOME` 不允许将其改到其他目录。本机该目录指向 `/Volumes/data/macOS-TestVM`，两台工作机均位于其 `tart/vms` 下。

同一工作机上的任务自动排队，不同工作机可并行。脚本在宿主机构建排队前将当前工作区的源码、测试、配置、依赖锁及验收脚本一并保存到临时目录，包含未提交修改。用例选择、`cacr-build` 构建和结果复核共用该快照。结果目录保留宿主机文件清单 `host-source.sha256` 和虚拟机运行包摘要 `source.sha256`。释放构建锁后才排队，客户机只校验、签名并运行测试包。排队期间其他任务更新源码不会改变这次测试。虚拟机在后台启动，关闭剪贴板、音频和 USB 共享，使用独立的签名、临时数据及测试版 `com.cacr92.quickreply.uitest`。结果取回后关闭本次启动的虚拟机。环境不可用时直接报错，不在本机桌面运行 UI 测试。

自动化测试不申请系统权限。权限分支使用注入结果，截图使用合成帧，文本和按键通过离屏事件验证。四项热键测试通过本次后台虚拟机的虚拟键盘触发真实组合键，核对搜索浮层、截图两种取消方式以及设置和短语录制器的冲突提示。无需 Runner 的按键投递权限。其余用例默认不开启虚拟键盘。测试不操作系统授权弹窗，不要求人工验收。

测试版的菜单快照只遍历应用菜单，不读取 Apple 菜单中的最近项目，也不加载外部系统服务。macOS 27.3.0 测试进程还会对 AppKit 的玻璃装饰窗口做焦点检查，避免它在菜单出现时尝试成为键盘焦点。该兼容代码仅编入虚拟机 UI 测试目标。

#### 其他项目如何复用

共享工作机叫 `macos-test-runner`，基础镜像叫 `macos-xcode-27.3-base`。本项目用 `cacrquickreply` 标识任务，通过 `./Scripts/ui-test.sh` 调用同一套调度逻辑。其他可信项目可使用独立命令 `macos-test-vm`，无需检出本仓库。已有共享调度器时，界面验收沿用它的排队和资源检查，数据目录或工作机映射不一致时会停止。更新输入规则时请保留本机的排队和维护功能。在新电脑上可把 `Scripts/macos_test_vm.py` 安装为 `~/.local/bin/macos-test-vm`，然后运行 `macos-test-vm setup`。

例如，另一个项目在其已校验的验收包目录运行以下命令。测试脚本和显式列出的文件进入客户机的临时目录，Bash 脚本将报告写入 `$MACOS_TEST_RESULTS`。本例通过 `../reports/<项目标识>/<运行编号>/artifacts/` 接收结果。

```bash
macos-test-vm status
macos-test-vm run --project example-app --script Scripts/test-in-vm.sh --input tests.tgz --input tests.sha256 --output "$PWD/../reports"
```

快捷回复和看图软件在 `macos-test-runner` 上通过 `run.lock` 排队。配方桌面、鸿蒙、Web 与官网在 `macos-test-runner-2` 上通过 `run-2.lock` 排队。两机可并行。已有基础镜像时使用 `macos-test-vm setup --project cacrfeedformula --local-only` 准备第二台。查询 `macos-test-vm status` 可核对工作机及目录。各项目独立管理缓存和测试签名，只清理自己的数据。禁止运行不可信代码或传入生产凭据。

#### 隔离测试常见问题

- **本机被抢焦点**。把窗口改为注入 `TestSupport.offscreenPresentation()`，按键直接交给处理函数。需要真实前台窗口的用例放进 `UITests/`，通过脚本在独立桌面上运行。测试结束后恢复焦点或剪贴板仍会干扰正在进行的操作。
- **虚拟机正在使用或未就绪**。同一台共享测试机一次只运行一组测试。查看宿主机构建日志以及本次 `vm.log` 和 `guest.log`，区分编译、排队、启动与测试阶段。请勿强制停止其他项目或工作区的任务或改在当前桌面执行。
- **构建时缺少模块名或默认配置**。检查宿主机的 XcodeGen 安装，保留同版本的 `bin/xcodegen` 和 `share/xcodegen/SettingPresets` 目录结构。`Scripts/ui-test-build.sh` 在宿主机校验依赖、生成工程并编译测试包。客户机只接收运行包、验收脚本和校验清单，不需要安装 XcodeGen。
- **签名卡住**。测试机保留独立的自签名身份，每次构建使用临时钥匙串并先试签。测试不依赖用户的登录钥匙串。遇到签名交互时应停止该次构建并修复签名流程，禁止点击授权弹窗。
- **首次解析依赖缓慢**。宿主机通过构建队列管理 SwiftPM 缓存。界面测试复用与锁定来源及提交匹配的仓库，并按锁定清单核验本地 Sparkle 压缩包。缓存缺失时由 Xcode 获取依赖。每次运行使用独立的源文件、构建目录和测试数据。

#### 查看结果

本机覆盖率见检查脚本输出的 `coverage.txt` 路径。每次界面测试默认在 `/Volumes/data/CaCrBuild/tmp/<构建编号>/reports/` 下创建独立目录，保留预期用例、构建摘要 `build.json`、构建命令原始输出 `build-log.json`、运行日志、应用与 Runner 控制台 `console-*.log`、Xcode 结果包和 `summary.json`。退出码 `0` 表示所选用例全部通过，`3` 表示存在跳过且无其他失败，其余非零状态表示运行异常或校验失败。漏跑、重复、意外执行的用例以及 Xcode 构建或运行时警告均会导致检查失败，警告详情保存在 `warnings` 和原始日志中。GitHub Actions 只执行版本校验、构建、签名和发布。

### 技术要点

- **填入机制**：清除旧剪贴板 → 写入短语 → `CGEvent` 模拟 ⌘V。这是 macOS 上跨 App 填入最可靠的方式，代价是需要辅助功能权限。
- **浮层不抢焦点**：`.nonactivatingPanel` 面板，隐藏后才投递按键，确保按键落入原 App 的输入框。
- **拼音搜索**：`CFStringTransform` 转拉丁并去声调，再做子序列匹配。
- **截图**：ScreenCaptureKit 按选区捕获（`SCScreenshotManager`），屏幕录制权限在入口预检并引导授权；打开浮层时先捕获全屏冻结快照（排除浮层窗口），预览与最终输出都从该快照裁剪。
- **长截图**采用手动滚动。首帧优先取框选时已冻结的原始像素，冻结画面尚未就绪时从实时画面开始。后续捕获排除边框和控制窗，按相同的屏幕像素坐标裁剪。Vision 检测相邻帧偏移，下滚时追加新行，回滚时从末尾移除相应行数，固定页眉和页脚各保留一次。
- **标注**：项目内对象模型 + Core Graphics 渲染，撤销/重做基于文档快照；渲染与画布交互均可在离屏环境测试。
- **Excel 导入**：[CoreXLSX](https://github.com/CoreOffice/CoreXLSX) 解析 `.xlsx`，按表头把「分类 / 标题 / 内容」映射到任意列；无表头时回退到 A / B / C。
- **自动更新**使用 [Sparkle 2](https://sparkle-project.org) 读取 GitHub Releases 的 `appcast.xml`，下载更新包并校验签名后安装。主菜单与状态栏右键菜单都有「检查更新…」

### 发布版代码混淆

Release 构建会替换项目两个 Swift 模块的二进制名称，隐藏存储属性与枚举分支的反射名称，并在签名前剥离主程序符号。系统服务、菜单动作、短语 JSON 字段、Sparkle 和第三方框架保留原来的接口。Debug 及界面测试工程保留原始名称。

打包时将匹配的调试符号单独保存在 `build/Symbols/<UUID>/QuickReply.dSYM`。需要定位崩溃时请在清理构建环境前单独归档，按 UUID 匹配对应版本。安装包和 Sparkle 更新包不包含这些符号。上述处理不能保护客户端内置的秘密，也不会隐藏全部类型名、字符串或程序逻辑。

### 发布流程

本地构建、诊断、验收和 CI 发布只针对原生 `arm64`。每个版本只发布一套适用于 Apple 芯片的 DMG 和 Sparkle 更新包。打包前运行 `xcrun lipo -archs build/CaCrQuickReply.app/Contents/MacOS/CaCrQuickReply`，主程序的输出应仅为 `arm64`。

发布流程通过 `Scripts/ci-toolchain.sh` 固定 Xcode 27.3（27C47）、Swift 6.4.4 和 macOS SDK 27.3。GitHub 托管机通过 `DEVELOPER_DIR` 选用该工具链，校验失败时在编译或导入签名证书前停止。本地可运行同一脚本核对当前工具链。两端的 macOS 系统版本单独记录，由各自的系统镜像决定。

**普通推送和 PR 不会自动启动 Release。** 只有推送到 `main` 且改动了 `Resources/Info.plist` 时，GitHub 才会自动启动 Release。它先比较整次推送前后的 `CFBundleShortVersionString`。只改其他字段或回退版本时，流程在这一步结束。

测试和质量检查在本地推送前完成。当版本号提升且高于最新发布版本（或尚无发布记录）时，Release 直接打包、签名并为本次提交创建 GitHub Release（`v<版本>`，附带 DMG、更新 zip 与 appcast.xml），不重复执行测试、覆盖率、诊断或性能检查。

打包脚本读取已签名应用的版本号和主程序架构，只接受 Apple 芯片版 `arm64`。生成更新清单和上传附件时，工作流直接使用打包步骤输出的文件路径。更新入口仍为 `releases/latest/download/appcast.xml`，历史版本保留原下载地址。

若发布失败，可以修复后在 GitHub Actions 中手动运行 **Release** 重试。手动运行 Release 直接构建发布，只有版本高于最新发布版本或尚无发布记录时才会发布。

首次使用需在仓库 Secrets 中配置：

| Secret | 内容 |
| --- | --- |
| `SPARKLE_PRIVATE_KEY` | Sparkle EdDSA 私钥（`generate_keys -x 文件` 导出的单行文本） |
| `SIGNING_CERT_P12` | `QuickReply Self-Signed` 身份的 p12 经 base64 编码 |
| `SIGNING_CERT_PASSWORD` | 上述 p12 的密码 |

仅在明确指定发版版本后修改 `Resources/Info.plist` 的 `CFBundleShortVersionString`。每次提交均按 [提交与协作规则](AGENTS.md#提交与协作规则) 先同步本地与远端 `main`，再同步任务工作树并验证。仅暂存本次发版文件，提交前复核主线，推送后确认本地与远端一致。

`CFBundleVersion` 由 `build.sh` 按版本号推导（1.1.0 → 1001000），无需手改。

## FAQ

**点了短语没有反应？**
在正式版的「设置 → 权限」中点「检查权限」。若尚未授权，按应用提示打开「系统设置 → 隐私与安全性 → 辅助功能」，确认已允许当前使用的应用。返回原输入框重试。自动化测试使用模拟权限结果。

**重新构建后填入失效了？**
先检查本次构建是否仍使用项目指定的 `QuickReply Self-Signed` 签名证书。签名身份变化后，在正式版「设置 → 权限」里点「检查权限」，按实际提示处理。

**⌥⌘Space 打不开浮层？**
默认热键是 **⌃⌥Space**。如果组合键已被占用，请在「设置 → 全局快捷键」中重新录制。应用会提示与自身其他快捷键的冲突。

**「登录时启动」无效？**
查看应用「设置 → 启动」中的状态提示。若显示需要批准，请在「系统设置 → 通用 → 登录项」中确认已允许正式版登录时启动。

**截图提示没有「屏幕录制」权限？**
打开 系统设置 → 隐私与安全性 → 屏幕录制，勾选 CaCrQuickReply，然后**重启应用**（系统只在启动时读取该权限）。若列表里没有 CaCrQuickReply，先在应用里触发一次「截图…」，让系统弹出授权提示后再勾选。

**支持 Intel Mac 吗？**
不支持。项目仅支持和验证 Apple 芯片的 Mac，不提供 Intel（`x86_64`）或 Universal 2 版本。

## License

[GPL-3.0](LICENSE)

本项目整体以 GNU General Public License v3.0 发布。截图与标注实现改编自 [Capso](https://github.com/lzhgus/Capso)（MIT），其原始 MIT 许可与来源说明保留在 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [CAPSO-LICENSE.txt](CAPSO-LICENSE.txt)；MIT 与 GPL-3.0 兼容，相关文件继续保留原有 MIT 声明。

<p align="center"><sub>CaCrQuickReply — 把重复输入，压缩成一次点击。</sub></p>
