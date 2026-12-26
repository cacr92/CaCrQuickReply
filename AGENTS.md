# CaCrQuickReply — 项目规则

本文件是仓库**唯一的**代理规则文件（AGENTS.md 标准），面向 Codex 等所有编码代理。直接编辑本文件即可，无需与其他文件同步。

## 项目概述

CaCrQuickReply 是一个 macOS 菜单栏快捷短语工具：点菜单栏图标或按全局热键（默认 ⌃⌥Space）唤起搜索浮层，把常用短语填入**当前焦点所在的输入框**；同时支持区域截图、长截图与截图标注。技术栈：Swift + SwiftUI/AppKit，SwiftPM（根清单 tools-version 5.9、Swift 5 语言模式；依赖清单要求 Swift 6.4+ 工具链），最低 macOS 15。无 Xcode 工程文件，全部通过命令行构建。

## 第一原则：成熟方案优先，禁止重复造轮子

**最高优先级，任何改动不得违反。** 写新代码前按顺序自问，命中即停：

1. **系统框架能做吗？** Foundation / AppKit / SwiftUI / Combine / Swift Testing / SMAppService / CFStringTransform —— 直接用。
2. **已有依赖能做吗？** 项目已选定的库直接用；不允许在成熟库旁边再造平行实现。
3. **有维护良好的开源库能做吗？** 选活跃、文档全、社区大的库，经 SwiftPM 引入并提交 `Package.resolved` 锁定版本。
4. **以上都没有，才允许手写。** 手写实现必须有测试锁定行为，并在一行注释里说明为什么不用现成方案。

同理适用于代码质量与内存管理：优先用语言/系统机制（ARC、`weak`、`deinit`、Swift Testing）和成熟工具，不手写内存管理设施，不发明测试框架。

已完成的选型（**不要回退、不要重写**）：

| 需求 | 选定方案 | 禁止事项 |
| --- | --- | --- |
| 全局热键 + 录制 UI | KeyboardShortcuts（sindresorhus） | 手写 Carbon `RegisterEventHotKey`、自制录制器 |
| 测试框架（单元/集成） | Swift Testing（`@Test`/`#expect`/`#require`） | 用 XCTest 写单元/集成测试、自写断言/测试框架 |
| 真机 UI 端到端 | XCUITest（Xcode 官方 UI 自动化），工程由 XcodeGen 生成、不入库 | 手写 CGEvent/AXUIElement/AppleScript 脚本驱动 UI |
| 测试中的时间控制 | CombineSchedulers `TestScheduler`（`DispatchQueue.test`） | 真实 `sleep`/等待、手写调度记录器 |
| UI 离屏渲染 | 系统 `NSHostingView` + `cacheDisplay` | 启动生产实例做 UI 验证 |
| 格式 / 静态检查 | Apple 官方 `swift format`（配置见 `.swift-format`） | 未格式化的提交、自写 lint 脚本 |
| 持久化 | Codable + JSON 原子写入 | 手写解析器 |
| Excel 导入 | CoreXLSX | 手写 zip 解压 / XML 解析 |
| 填入 | NSPasteboard + PasteboardBackup + CGEvent 模拟 ⌘V | 轮询焦点控件等不可靠方案 |
| 拼音 | `CFStringTransform` | 自带拼音表 |
| 登录启动 | SMAppService | 手写 LaunchAgent plist |
| 截图捕获 | ScreenCaptureKit（项目内 `ScreenCaptureService`） | 手写 CGWindowListCreateImage / 轮询截屏 |
| 长截图 | 项目内 ScrollCaptureController + ScrollStitcher（manual 模式，改编自 Capso MIT） | 自写滚动拼接算法 |
| 截图标注 | 项目内标注对象模型 + 渲染器（改编自 Capso MIT） | 自写标注系统 |
| 自动更新 | Sparkle 2（`SPUStandardUpdaterController`，GitHub Releases appcast） | 自写更新检查 / 下载 / 安装逻辑 |
| CI 自动构建发布 | GitHub Actions（`.github/workflows/release.yml`） | 自写发布脚本或第三方发布服务 |

## 内存管理（必须测试锁定）

- 闭包一律 `[weak self]`（除非对象生命周期明确覆盖闭包），跨对象引用不得成环。
- 持有系统资源的对象（`Timer`、`NSEvent` 本地监听、`NotificationCenter` observer、`NSStatusItem`、`NSWindow`）**必须在 `deinit` 释放/注销**。
- 每个持有资源、订阅或闭包的对象都要有「释放即销毁」测试：weak 引用断言为 `nil`。见 `Tests/QuickReplyAppTests/MemoryTests.swift`；新增此类对象必须同步补测试。
- 定时器 block、`addLocalMonitorForEvents`、Combine `sink` 必须捕获 `[weak self]`。

## 环境与常用命令

```bash
./Scripts/check.sh                             # 提交门槛：严格格式检查 + 构建 + 全部测试
./Scripts/check.sh --coverage                  # 同上，并生成覆盖率（行覆盖 ≥65%，MIN_COVERAGE 可调）
swift build                                    # 编译
swift format lint --strict --recursive Sources Tests UITests   # 格式检查（提交前必须零输出）
swift test                                     # 全部测试（提交前必须全绿）
./Scripts/ui-test.sh                           # XCUITest 真机 UI 端到端全量（需 Xcode + brew 安装的 XcodeGen）
./Scripts/ui-test.sh testPeekFavoriteFilterShowsFavoritesOnly   # 只跑本次改动相关的 XCUITest 用例（开发迭代用）
./build.sh debug                               # 开发版 .app（debug 配置，功能测试用）→ build/CaCrQuickReply.app
./build.sh                                     # release 版 .app → build/CaCrQuickReply.app
./Scripts/package.sh                           # 生产安装包（release + DMG + Sparkle 更新 zip）→ dist/
open build/CaCrQuickReply.app                      # 启动（菜单栏图标，无 Dock 图标）

# 修改 Swift 代码后统一格式：
swift format --in-place --recursive Sources Tests UITests
```

依赖只有 KeyboardShortcuts、CoreXLSX、ZIPFoundation（限制 Excel 解压体积，CoreXLSX 已传递依赖）、CombineSchedulers（时间调度抽象，测试用 `TestScheduler` 驱动虚拟时间）与 Sparkle（自动更新，binaryTarget），首次构建由 SwiftPM 自动解析（combine-schedulers 1.2.2 与 KeyboardShortcuts 3.1 的清单要求 Swift 6.4+ 工具链，需 Xcode 27 或对应命令行工具）。截图与标注实现已内化为本项目源码，位于 `Sources/QuickReply/Screenshot/Capture|Annotation`（改编自 [Capso](https://github.com/lzhgus/Capso)，MIT；许可与来源见 `THIRD_PARTY_NOTICES.md` 与 `CAPSO-LICENSE.txt`），直接维护、可自由修改，不再以外部包形式引入。XcodeGen 只是生成本地 XCUITest 工程的开发生成器（`brew install xcodegen`），不是运行时依赖。构建产物在 `.build/`、`build/` 与 `dist/`，均已 gitignore。

`Scripts/ui-test.sh` 的三个环境约束（不要删）：UI 测试构建产物放内置磁盘（外置卷上 dyld 偶发停顿会卡死启动）；测试前用 `lsregister -f` 把 App 固定到最新构建（同一 bundle id 的旧注册会让 testmanagerd 启动失败）；macOS 27 / Xcode 27 存在已知的 XCUITest 启动卡死，脚本做一次有界重试。

## Skills（Swift/Apple 开发技能）

开发 Swift/Apple 平台代码前，先按场景调用对应 Skill；不支持 Skill 工具的代理直接读取对应 `SKILL.md`。Skill 只提供方法与检查清单，与本文件或「第一原则」冲突时，一律以本文件为准。本机已启用 `swift-lsp@claude-plugins-official`（SourceKit-LSP），Swift 代码定位与诊断优先使用 LSP。

### 已安装/内置、可直接调用

| 场景 | Skill | 说明 |
| --- | --- | --- |
| macOS UI 设计评审、HIG 合规、深色模式、无障碍 | `apple-design` | Apple HIG（含 macOS 专页）审查与设计打磨；改窗口、浮层、设置页时使用 |
| SwiftUI Liquid Glass | `swiftui-liquid-glass` | 原生 `glassEffect` / `GlassEffectContainer`；项目最低 macOS 15，只能在 `#available(macOS 26, *)` 下使用并提供回退。Web/CSS 的 `liquid-glass`、`liquid-glass-design` 不适用于原生 App |
| 新功能/缺陷测试先行 | `tdd` | 红-绿-重构，与「先写失败测试」一致 |
| 难 bug、性能回归 | `diagnosing-bugs` | 先建立可复现的 feedback loop，再定位根因 |
| 代码评审 | `code-review`、`ponytail-review` | 前者按仓库标准 + 需求规格双轴审；后者侧重正确性、风险、性能与过度设计 |
| 模块/接口设计 | `codebase-design` | 深模块、接口、seam 词汇 |
| 提交前安全审查 | `security-review` | 审查待提交改动的安全问题 |
| 发布说明 | `changelog-generator` | 从 git 提交生成用户可读更新说明 |

### Apple 官方 Xcode 技能（已安装）

已从 Xcode 27 官方插件导出目录安装到共享技能目录 `~/.agents/skills/`（`~/.claude/skills/` 中已建立链接；源目录由 `xcrun agent plugin path --plugin-format claude` 输出）。Xcode 升级后若导出目录变化，按该命令重新复制同步；也可在交互式终端执行 `claude plugin install xcode@claude-plugins-official` 改为插件方式启用（注意避免与用户级技能重复）。

| 场景 | Skill | 说明 |
| --- | --- | --- |
| 写/改/评审 SwiftUI | `swiftui-specialist` | Apple 官方最佳实践：@State/@Observable、ForEach 身份、动画、本地化、软废弃 API |
| 测试现代化 | `modernize-tests` | XCTest → Swift Testing；XCUITest 保持 XCTest（与项目分层一致） |
| 性能/卡顿/内存 | `xctrace` | Apple 官方 Instruments/xctrace 指引 |
| UI 无障碍审计 | `accessibility-voiceover-specialist`、`accessibility-dynamic-type-specialist`、`accessibility-sufficient-contrast-specialist` | 新增/修改可见 UI 时按需审计 |
| 窗口尺寸与多窗口适配 | `app-resizability` | 可调整窗口、分屏、多窗口布局时使用 |
| 新系统 API | `swiftui-whats-new-27` 等 | 仅作参考；不得据此提高最低部署版本，超出 macOS 15 的 API 必须 `#available` 门控并回退 |

### 社区高质量技能（已全局安装）

安装与更新使用 `npx skills`（本机已全局安装到共享目录 `~/.agents/skills/`，Claude Code、Codex 等代理共用）；使用前先读其 `SKILL.md`，不接受与项目规则冲突的建议。

| 场景 | Skill | 安装量 | 说明 |
| --- | --- | --- | --- |
| Swift 语言、并发、ARC、性能 | `write-swift`（`emilkowalski/skills`） | 213K | 现代 Swift 写法；项目为 Swift 5 语言模式，只采用兼容部分 |
| SwiftUI 全面评审 | `swiftui-pro`（`twostraws/swiftui-agent-skill`） | 41K | Paul Hudson；API、数据流、导航、性能、无障碍 |
| SwiftUI（iOS/macOS） | `swiftui-expert-skill`（`avdlee/swiftui-agent-skill`） | 38K | Antoine van der Lee；含 macOS、Liquid Glass 与新 API |
| Swift Testing | `swift-testing-pro`（`twostraws/swift-testing-agent-skill`） | 12K | 单元/集成测试优先参考 |
| Swift 并发 | `swift-concurrency`（`avdlee/swift-concurrency-agent-skill`） | 18K | async/await、actor、数据竞争 |
| SwiftUI 性能审计 | `swiftui-performance-audit`（`dimillian/skills`） | 11K | 性能热点审查 |
| macOS HIG（菜单栏/窗口/快捷键） | `macos-design-guidelines`（`ehmo/platform-design-skills`） | 5.2K | 面向 SwiftUI/AppKit 的可执行 macOS 设计规则 |

使用规则：同一场景优先使用 Apple 官方技能，社区技能作为补充评审；技能示例若与项目技术选型（Swift Testing、XCUITest、CombineSchedulers、最低 macOS 15、Swift 5 语言模式）或「第一原则」冲突，一律以本文件为准；不要因技能示例引入新依赖、升级部署版本或改写测试框架。

## 工程结构

- `Sources/QuickReplyCore/` — 纯逻辑，不依赖 AppKit UI，全部可单测：短语模型与存储（PhraseStore）、模板引擎（TemplateEngine）、拼音/子序列搜索（FuzzySearch）、剪贴板备份（PasteboardBackup）。
- `Sources/QuickReply/` — 可执行目标，AppKit/SwiftUI 组装层：App（Coordinator/AppDelegate/SettingsStore/HotKeys）、MenuBar（StatusBar/FloatingPanel/PanelController）、Features（Peek/Manager/Settings 的 View + ViewModel）、Services（PasteService/ClipboardHistory）、Screenshot（选区浮层、标注编辑器、长截图 HUD 与流程编排）。
- `Sources/QuickReply/Screenshot/Capture/` — 项目内截图引擎：区域捕获（ScreenCaptureKit）、选区几何、窗口子区域命中（Accessibility）、长截图拼接（Vision 偏移检测）；`Annotation/` — 标注对象模型与渲染器。改编自 Capso（MIT），文件头保留来源注释，可直接修改。
- `Tests/QuickReplyCoreTests/` — Core 的 Swift Testing 测试；`Tests/QuickReplyAppTests/` — 可执行目标测试（`@testable import QuickReply`）、内存测试与共享 fixture（`TestSupport`）。
- `UITests/` — XCUITest 真机端到端测试与 XcodeGen 工程描述 `project.yml`（生成的 `.xcodeproj` 在 `UITests/`，已 gitignore，不入库）；由 `Scripts/ui-test.sh` 驱动。

原则：**业务逻辑优先放 QuickReplyCore 或 ViewModel**（依赖可注入、可测试）；View 只做展示与系统弹窗（NSAlert/NSOpenPanel）。

## 关键行为约束（破坏会导致功能不可用）

1. **填入时序不可调换**：隐藏浮层 → 等待约 120ms（让焦点回到原 App）→ 直接清除剪贴板并写入短语（不备份/不还原旧剪贴板，避免超大剪贴板阻塞填入）→ 投递 ⌘V →（按设置）投递回车。
2. 浮层是 `.nonactivatingPanel`，**不得激活本 App**，否则原输入框丢失焦点。
3. 模拟按键受 TCC 管控：入口用 `CGPreflightPostEventAccess()` 检查，未授权时调用 `CGRequestPostEventAccess()` 并**以它的返回值为准**（preflight 可能滞后），仍拒绝再引导去系统设置，不要静默失败。
4. Bundle ID `com.cacr92.quickreply`，`LSUIElement=true`；数据位于 `~/Library/Application Support/com.cacr92.quickreply/phrases.json`（原子写入，损坏时备份 `.corrupt` 并重建示例数据）。
5. 签名固定为自签名证书 `QuickReply Self-Signed`（`Scripts/setup-signing.sh` 创建）：TCC 授权锚定证书而非 cdhash，重建后辅助功能授权保持有效。不要退回 ad-hoc 签名，否则每次重建授权都会失效。
6. 截图需要**屏幕录制**权限：入口用 `CGPreflightScreenCaptureAccess()` 检查，失败时调用 `CGRequestScreenCaptureAccess()` 并**以它的返回值为准**（已授权时直接返回 true、不弹框；preflight 可能滞后），仍拒绝再引导去系统设置（授权后需重启应用），不得静默失败。
7. 长截图固定为手动模式：用户自己滚动，Vision 检测帧偏移拼接；不得改为模拟滚轮（会引入辅助功能权限依赖且不可靠）。
8. 截图入口：菜单栏右键菜单与应用菜单的「截图…」「长截图…」，以及可自定义的全局热键（默认 ⌃⌥X，`KeyboardShortcuts.Name.screenshot`）。打开框选浮层时立即捕获全屏冻结快照（ScreenCaptureKit 排除浮层窗口自身），选区预览与复制/编辑输出都复用该快照裁剪，窗口后续变化不改变截图内容；框选浮层支持：鼠标悬停自动推荐并高亮**指针下的窗口子区域**（Accessibility 命中测试窗格/列表/控件，最小 24pt；未授权辅助功能或无 AX 树时退化为整个窗口，按住 ⌥ 强制整窗；单击即选中并显示快捷标注栏）、文字标注在点击处**内联输入**（所见即所得，回车提交、Esc 取消，不弹输入框）、Esc **或鼠标右键**取消、选区下方快捷标注栏（矩形/箭头/文字/马赛克/高亮/颜色 + 一键「复制」到剪贴板 + 进入编辑器；屏幕下方无空间时贴在选区底部，可拖动挪开）、选区就绪后按 **L** 进入长截图、**↵ 直接复制**（不自动打开编辑器）。标注编辑器提供「复制」（⌘C，PNG 写入剪贴板）、「保存」（⌘S，PNG 文件）与「关闭」（Esc）。应用主题（跟随系统/浅色/深色）在设置「外观」中调整，作用于主窗口、搜索浮层、设置页与全部截图界面（选区浮层、快捷标注栏、长截图 HUD、标注编辑器）。

## 代码约定

- 4 空格缩进（`.swift-format` 强制），标识符与代码注释用英文，UI 文案用中文。
- 避免不必要的强制解包；系统弹窗逻辑留在 View 层，ViewModel 不弹窗（便于测试）。
- 注释只写代码本身看不出的「为什么」，一行即可。
- 修改共享代码前先全文搜索其调用方，从根因处改一次。
- 新增第三方依赖前必须对照「第一原则」；能用系统框架解决的不加库。

## 测试要求

### 测试技术栈（固定，不要自造轮子）

- **单元、集成、离屏渲染测试固定为 Swift Testing**（Apple 官方）：断言用 `#expect`/`#require`/`Issue.record`，参数化用 `@Test(arguments:)`；这些层不新增 XCTest 用例。
- **真机 UI 端到端固定为 XCUITest**（Apple 官方 UI 自动化框架）：`UITests/` 中的 XCTest 用例只用于驱动真实 App 界面，不得下沉为单元/集成测试。
- XCUITest 工程由 **XcodeGen** 从 `UITests/project.yml` 生成（生成物 `UITests/*.xcodeproj/` 已 gitignore，不入库）。XcodeGen 是**必需的开发依赖**：未安装时先 `brew install xcodegen`，不得以工具缺失为由跳过 UI 测试；运行入口是 `Scripts/ui-test.sh`。
- 延迟/时序用 **CombineSchedulers** 的 `DispatchQueue.test` 推进虚拟时间，禁止 `sleep`、真实等待或手写调度记录器。
- Swift Testing 层的 UI 验证用系统 **`NSHostingView`** 离屏构建、布局并绘制（与生产隔离）；XCUITest 层负责驱动真实窗口与系统交互。
- 测试替身用语言级闭包/轻量 spy，或注入的临时实现；禁止引入代码生成类 mock 框架，禁止自研测试框架、断言库、时钟。
- 禁止手写 CGEvent/AXUIElement/AppleScript 脚本来替代 XCUITest 驱动 UI；系统交互一律交给 XCUITest。**唯一例外**：全局热键的真实按键必须在 HID 层投递（`CGEvent.post(tap: .cghidEventTap)`），因为 XCUITest 的 `typeKey` 只进入目标 App 的事件队列，永远不会触发系统级 Carbon 热键，Apple 也没有提供对应 API。该事件只用于跨越这一个系统边界，结果断言仍由 XCUITest 完成。

### 测试分层（任何功能或修复都必须补齐对应层）

| 层级 | 要求 | 位置 |
| --- | --- | --- |
| 单元测试 | 每个公开类型/方法至少一个用例，覆盖分支、边界、错误路径与默认值 | `QuickReplyCoreTests/`、`QuickReplyAppTests/` |
| 集成测试 | 两个以上组件真实接线（Store↔ViewModel、History↔ViewModel、Coordinator↔PasteService 等），外部依赖注入为临时对象 | `QuickReplyAppTests/` |
| 端到端测试（逻辑层） | 从用户操作入口到最终效果（如 选择短语→模板展开→写剪贴板→⌘V→回车→还原→使用次数+1；新建→编辑→保存→排序→收藏→复制→删除→重载校验落盘） | `EndToEndTests.swift` |
| UI 离屏渲染 | 每个窗口根视图（Peek / Manager / Settings）用临时数据构建、布局、绘制；新增窗口或大改视图必须补 | `ViewRenderingTests.swift` |
| 真机 UI 端到端 | 驱动隔离的测试版 App 完成真实用户操作：状态栏/快捷键唤起浮层、搜索选择、填入目标 App；管理页新建/编辑/保存/收藏/删除/真实拖拽排序；设置持久化与权限引导；每个用户可见交互入口至少一条路径 | `UITests/`（XCUITest） |
| 内存释放 | 持有 Timer / 监听 / observer / 状态栏项 / 窗口 / 跨对象闭包的对象，释放后 weak 引用必须为 `nil` | `MemoryTests.swift` |

### 强制规则

- **全功能自动化（最高优先级）**：所有用户可见功能都必须有自动化测试，不允许以“系统胶水”“需要权限”“界面难测”为由只留人工验证。每个功能按分层补齐：单元（分支/边界/错误路径）、集成（组件真实接线）、端到端（用户入口到最终效果）、XCUITest（真实窗口/菜单/快捷键/弹窗/拖拽/权限引导）。权限与系统弹窗属于自动化范围：未授权时断言引导路径或入口存在，授权后同一套用例必须全自动跑通。
- **XCUITest 必须真实运行**：新增或修改任何 UI、菜单、快捷键、窗口行为后，必须运行覆盖该改动的 XCUITest 用例并全绿（`./Scripts/ui-test.sh <用例名…>`，如 `./Scripts/ui-test.sh testPeekFavoriteFilterShowsFavoritesOnly`）；只写用例不运行视为未完成。开发迭代只跑本次改动相关的用例，不要每次跑全量；改动共享 UI 基础设施时再跑全量。工具或权限缺失时先安装/授权，不得跳过。
- **XCUITest 会真实占用屏幕与鼠标**：macOS 没有本地 headless 模式，它必须在已登录的图形会话里合成事件。日常迭代只按需跑相关用例；无人值守的批量运行放 CI Mac 或虚拟机（Tart / Anka / GitHub Actions）。键盘输入类交互（搜索、编辑文本）优先由 ViewModel 测试覆盖——本机合成按键会触发系统输入法授权框，抢焦点并关掉非激活浮层；XCUITest 只保留系统边界与点击类交互（状态栏、菜单、热键、权限引导）。测试模式（`UITestMode`，由 `QUICKREPLY_SUPPORT_DIR` 判定）下禁止发起真实 TCC 请求、跳过首次引导，并使用按运行目录派生的独立 `UserDefaults` suite，避免上一轮的设置泄漏到下一轮。
- **缺陷修复**：先写能复现缺陷的失败测试，再修复到通过；测试必须留在仓库中防回归。界面缺陷必须用 XCUITest 复现真实操作路径。
- **新增功能**：每个分支至少一个单元测试，外加一条集成或端到端用户路径；新增窗口视图必须补离屏渲染测试；每个用户可见交互入口（按钮、菜单、快捷键、拖拽、开关）必须补 XCUITest 路径。
- **禁止零测试入库**：新增公开类型/方法必须有测试引用。系统/框架胶水（`NSAlert`、`NSOpenPanel`、`SMAppService`、`KeyboardShortcuts` 全局注册等）可例外，但必须先把可测逻辑下沉到 ViewModel/Service 再测，并由 XCUITest 覆盖真实弹窗/快捷键路径。
- 新增或修改非平凡逻辑（分支、解析、存储、搜索、时序参数）必须带测试。
- **Swift Testing 层必须与生产完全隔离**：只使用临时目录、独立 UserDefaults suite、私有 NSPasteboard 和注入的临时 `phrases.json`；不得启动、退出或替换 `/Applications/CaCrQuickReply.app`，不得读写 `~/Library/Application Support/com.cacr92.quickreply` 下的真实数据。
- **XCUITest 层隔离规则**：只启动由 `UITests/project.yml` 构建的测试版 App（独立 bundle id `com.cacr92.quickreply.uitest`），`QUICKREPLY_SUPPORT_DIR` 必须指向一次性临时目录；不得启动/终止/替换正在运行的正式实例（bundle id 不同，LaunchServices 不会互相影响）；测试前快照真实剪贴板并在测试结束恢复；不得读写真实数据目录。
- **TCC 权限（人工步骤）**：模拟按键与截屏都是系统安全边界。① 给测试版 App 授予辅助功能权限（启用真实填入路径）；未授权时，XCUITest 必须断言「权限引导」路径而不是静默跳过。该 App 用 `QuickReply Self-Signed` 签名（`Scripts/setup-signing.sh` 创建），授权一次后重建仍有效。② 给 `QuickReplyUITests-Runner` 授予辅助功能权限（允许 HID 层投递真实全局热键）；Runner 与测试版 App 一样使用 `QuickReply Self-Signed` 证书签名，授权锚定证书根而非 cdhash，**授权一次后重建仍有效**。（Runner 由 Xcode 注入 `com.apple.security.app-sandbox`，签名方式并不改变这一点：沙箱化的 Runner 只读取共享临时目录，写入由未沙箱化的测试版 App 完成，因此无需 ad-hoc。）未授权时热键用例以 `XCTSkip` 明确提示而不是悄悄通过，需要真机验证全局热键时请在当次构建后授权再跑。③ 截图在 `UITestMode` 下完全不触碰 TCC：`ensurePermission` 直接放行、`WindowDetector` 跳过 `SCShareableContent`、`ScreenshotService.capture` 返回合成图，所以截图浮层/快捷栏/编辑器/标注复制的 XCUITest 无需**屏幕录制**权限即可全自动跑通，也不会弹出系统授权框（真实截图/长截图走单元测试与人工验证）。**授权是一次性人工步骤，不是跳过测试的理由**。
- 需要 UI 目视验证时，Swift Testing 层用注入的临时数据离屏渲染（`NSHostingView`）；真实交互验证交给 XCUITest，不得为验证而启动或替换用户正在使用的生产实例。
- 新增持有 Timer / 监听 / observer / 状态栏项 / 窗口的对象时，必须在 `MemoryTests.swift` 补「释放即销毁」测试。
- 提交门槛：`./Scripts/check.sh` 全绿（严格格式检查 + 构建 + `swift test`）+ 本次改动相关的 XCUITest 用例全绿；改动共享 UI 基础设施时跑全量 `./Scripts/ui-test.sh`。普通推送和 PR 不触发 CI 或 Release。自动发版和手动检查共用 `./Scripts/check.sh --coverage`。
- 覆盖率下限：全量测试行覆盖率不得低于 65%（`./Scripts/check.sh --coverage` 强制）；新增或修改逻辑应补测试，而不是调低 `MIN_COVERAGE`。

### 功能 → 测试清单（新增功能时同步扩充）

| 功能 | 主要测试 |
| --- | --- |
| 短语模型、CRUD、持久化、导入导出、排序 | `PhraseTests`、`PhraseStoreTests` |
| 分组管理、批量操作、删除撤销、每日备份、损坏恢复 | `PhraseStoreTests`、`ManagerViewModelTests` |
| 模板变量（格式 / 默认值 / 记忆值）、拼音搜索、Excel 导入 | `TemplateEngineTests`、`FuzzySearchTests`、`ExcelImporterTests` |
| 剪贴板备份、历史与隐私过滤 | `PasteboardBackupTests`、`ClipboardHistoryTests` |
| 管理界面（搜索/筛选/排序/收藏/复制/删除/保存/批量/富文本） | `ManagerViewModelTests`、`ViewRenderingTests`、`EndToEndTests` |
| 搜索浮层（筛选/筛选顺序拖拽与持久化/选择/快捷填入/悬停提示/剪贴板条目/新建） | `PeekViewModelTests`、`ViewRenderingTests`、`SettingsStoreTests`、`EndToEndTests`、`UITests` |
| 填入管线（模板/剪贴板/⌘V/回车/还原/次数/权限/富文本） | `PasteServiceTests`、`EndToEndTests` |
| 面板按键、窗口行为与浮层定位 | `PanelControllerTests` |
| 全局热键、单条短语快捷键与双击修饰键 | `HotKeysTests`、`DoubleTapDetectorTests` |
| 菜单、状态栏与常用短语子菜单 | `MenuAndStatusBarTests` |
| 设置持久化（含浮层位置、剪贴板暂停） | `SettingsStoreTests` |
| 系统集成（Services / URL Scheme） | `AutomationTests` |
| 首次引导、资源释放 | `ViewRenderingTests`、`MemoryTests` |
| 真机 UI：状态栏/浮层/搜索筛选/填入/管理/设置/剪贴板转短语 | `UITests/QuickReplyUITests.swift`（XCUITest） |
| 自动更新入口（主菜单/状态栏「检查更新…」、无 feed 时不启动） | `MenuAndStatusBarTests`、`AppUpdaterTests`、`UITests` |
| CI 与发布触发条件、版本比较和异常处理 | `ReleaseWorkflowTests` |
| 截图（选区几何/窗口推荐/窗口子区域/快捷标注栏/拖动/主题/捕获/长截图拼接/标注对象与渲染/复制/保存/热键/菜单） | `ScreenshotTests`、`CaptureGeometryTests`、`CaptureOverlayTests`、`ScrollCaptureTests`、`AnnotationDocumentTests`、`AnnotationRendererTests`、`AnnotationTypesTests`、`HotKeysTests`、`MenuAndStatusBarTests`、`MemoryTests`、`UITests`（菜单/浮层/快捷栏/主题设置） |

## 版本号规则（最高优先级）

- `Resources/Info.plist` 的 `CFBundleShortVersionString` 只能由用户明确要求时修改；当前软件版本保持 `1.0.0`。
- 禁止根据 `CHANGELOG.md` 的版本标题或条目、提交记录、发布说明、最新 release 自行提升、同步或回退软件版本号。
- 需要发版时，先得到用户明确指定的版本号，再修改 plist；`CHANGELOG.md` 只记录变更，不驱动版本号。

## 自动更新与 CI 发布

- 自动更新用 Sparkle（`Sources/QuickReply/App/AppUpdater.swift` 是唯一接触 Sparkle 的地方）；信息源是 `Resources/Info.plist` 的 `SUFeedURL`（`releases/latest/download/appcast.xml`）与 `SUPublicEDKey`。Bundle 没有 `SUFeedURL` 时更新器不启动。
- `CFBundleVersion` 由 `build.sh` 从 `CFBundleShortVersionString` 推导（1.2.3 → 1002003）；版本号修改必须遵守上面的「版本号规则」。
- `.github/workflows/release.yml` 仅在推送到 `main` 且改动 `Resources/Info.plist` 时自动启动。版本号必须比本次推送前更高，且高于最新 release tag（或尚无发布记录），才调用 `ci.yml` 测试，随后打包、签名并发布 DMG、zip 与 appcast.xml。版本查询失败时中止。
- 手动运行 CI 只做检查。手动运行 Release 可重试发布，仍需通过检查并满足高于最新 release 或首次发布的条件。
- 所需 secrets：`SPARKLE_PRIVATE_KEY`（EdDSA 私钥，`generate_keys -x` 导出）、`SIGNING_CERT_P12` + `SIGNING_CERT_PASSWORD`（`QuickReply Self-Signed` 身份）。私钥与证书绝不入库；缺失时 CI 明确失败或警告，不回退 ad-hoc 交付更新包。
- 更新包必须是 zip（`ditto`），保留 `Sparkle.framework` 符号链接与签名；`build.sh` 从内到外重签嵌套代码（XPC services → Updater.app → Autoupdate → framework → App），不要用 `--deep`。

## 常见易错点（代理必读，均真实发生过）

动相关代码前逐条对照：

- **TCC preflight 会滞后**：`CGPreflight…Access()` 可能在实际已授权时返回 false。必须以 `CGRequest…Access()` 的返回值为准（已授权时直接返回 true、不弹框）；忽略返回值会让用户每次都被要求重新授权（截图与填入都踩过）。`UITestMode` 下禁止发起真实 TCC 请求，测试断言引导路径。
- **用户可见文案不得硬编码 App 名**：UI 测试版是独立 App（`com.cacr92.quickreply.uitest`，名称「CaCrQuickReply UITest」），在 TCC 中是独立条目。权限引导与错误提示一律用 `AppInfo.displayName`，否则会引导用户勾错条目。
- **窗口子区域识别必须用 App 作用域的 AX 命中测试**：`AXUIElementCopyElementAtPosition` 要传目标窗口所属 App 的 AX 元素（`AXUIElementCreateApplication(ownerPID)`），传 system-wide 会命中最上层的全屏截图浮层自己。该能力依赖辅助功能权限，未授权时静默退化为整窗，**不得**在截图流程里发起 TCC 请求；无响应 App 需限制 AX messaging timeout，避免卡住悬停。
- **应用级主题用 `NSApp.appearance`**：一个赋值覆盖所有窗口/面板，这是系统机制；不要逐窗口传 `NSAppearance` 另造主题管线。用户说「主题」默认指整个应用（曾只做截图主题被纠正）。`NSColor.cgColor` 会把动态色固化，layer 背景必须在 `viewDidChangeEffectiveAppearance` 或 `draw` 时重新解析。
- **XCUITest 拖动浮层内自定义控件**：对无边框浮层里的自定义 AX 元素直接 `press(forDuration:thenDragTo:)` 会被当成 ScrollView 而失败（`Failed to swipe ... Descendants matching type ScrollView -> Group`）；macOS 27 上它甚至一个事件都不投递。用 `coordinate(withNormalizedOffset:)` 算好起点，改用 `click(forDuration:thenDragTo:)`（仓库里拖拽排序的写法）。
- **SourceKit/LSP 诊断有索引延迟**：刚改完代码常报「no member / cannot convert」等假错误；以 `swift build`、`swift test` 的结果为准，不要为假诊断回退正确改动。
- **难复现缺陷先建 feedback loop**：按 `diagnosing-bugs` 技能执行；改 UI/主题后按 `apple-design`、`swiftui-specialist` 的检查清单自查。

## 提交与协作规则

- 分支 `main`，远端 `origin` = https://github.com/cacr92/CaCrQuickReply，保持本地与远端一致。
- 提交信息用中文、Conventional Commits 前缀：`feat:` `fix:` `refactor:` `test:` `docs:` `chore:`。
- 不提交 `.build/`、`build/`、`dist/`、`.DS_Store`、任何密钥或本地配置。
- 不要在未运行测试的情况下声称改动完成；涉及权限、热键、焦点行为的改动需在回复中注明「需人工验证」的部分。
