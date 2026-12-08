# QuickReply — 项目规则

本文件是仓库**唯一的**代理规则文件（AGENTS.md 标准），面向 Codex 等所有编码代理。直接编辑本文件即可，无需与其他文件同步。

## 项目概述

QuickReply 是一个 macOS 菜单栏快捷短语工具：点菜单栏图标或按全局热键（默认 ⌃⌥Space）唤起搜索浮层，把常用短语填入**当前焦点所在的输入框**。技术栈：Swift + SwiftUI/AppKit，SwiftPM（tools-version 5.9，Swift 5 语言模式），最低 macOS 14。无 Xcode 工程文件，全部通过命令行构建。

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
| 测试框架 | Swift Testing（`@Test`/`#expect`/`#require`） | 新增 XCTest 用例 |
| 格式 / 静态检查 | Apple 官方 `swift format`（配置见 `.swift-format`） | 未格式化的提交、自写 lint 脚本 |
| 持久化 | Codable + JSON 原子写入 | 手写解析器 |
| Excel 导入 | CoreXLSX | 手写 zip 解压 / XML 解析 |
| 填入 | NSPasteboard + PasteboardBackup + CGEvent 模拟 ⌘V | 轮询焦点控件等不可靠方案 |
| 拼音 | `CFStringTransform` | 自带拼音表 |
| 登录启动 | SMAppService | 手写 LaunchAgent plist |

## 内存管理（必须测试锁定）

- 闭包一律 `[weak self]`（除非对象生命周期明确覆盖闭包），跨对象引用不得成环。
- 持有系统资源的对象（`Timer`、`NSEvent` 本地监听、`NotificationCenter` observer、`NSStatusItem`、`NSWindow`）**必须在 `deinit` 释放/注销**。
- 每个持有资源、订阅或闭包的对象都要有「释放即销毁」测试：weak 引用断言为 `nil`。见 `Tests/QuickReplyAppTests/MemoryTests.swift`；新增此类对象必须同步补测试。
- 定时器 block、`addLocalMonitorForEvents`、Combine `sink` 必须捕获 `[weak self]`。

## 环境与常用命令

```bash
swift build                                    # 编译
swift format lint --recursive Sources Tests    # 格式 / 静态检查（提交前必须零输出）
swift test                                     # 全部测试（提交前必须全绿）
./build.sh debug                               # 开发版 .app（debug 配置，功能测试用）→ build/QuickReply.app
./build.sh                                     # release 版 .app → build/QuickReply.app
./Scripts/package.sh                           # 生产安装包（release + DMG）→ dist/QuickReply-<版本>.dmg
open build/QuickReply.app                      # 启动（菜单栏图标，无 Dock 图标）

# 修改 Swift 代码后统一格式：
swift format --in-place --recursive Sources Tests
```

依赖只有 KeyboardShortcuts 与 CoreXLSX，首次构建由 SwiftPM 自动解析。构建产物在 `.build/` 与 `build/`，均已 gitignore。

## 工程结构

- `Sources/QuickReplyCore/` — 纯逻辑，不依赖 AppKit UI，全部可单测：短语模型与存储（PhraseStore）、模板引擎（TemplateEngine）、拼音/子序列搜索（FuzzySearch）、剪贴板备份（PasteboardBackup）。
- `Sources/QuickReply/` — 可执行目标，AppKit/SwiftUI 组装层：App（Coordinator/AppDelegate/SettingsStore/HotKeys）、MenuBar（StatusBar/FloatingPanel/PanelController）、Features（Peek/Manager/Settings 的 View + ViewModel）、Services（PasteService/ClipboardHistory）。
- `Tests/QuickReplyCoreTests/` — Core 的 Swift Testing 测试；`Tests/QuickReplyAppTests/` — 可执行目标测试（`@testable import QuickReply`）、内存测试与共享 fixture（`TestSupport`）。

原则：**业务逻辑优先放 QuickReplyCore 或 ViewModel**（依赖可注入、可测试）；View 只做展示与系统弹窗（NSAlert/NSOpenPanel）。

## 关键行为约束（破坏会导致功能不可用）

1. **填入时序不可调换**：隐藏浮层 → 等待约 120ms（让焦点回到原 App）→ 备份并写入剪贴板 → 投递 ⌘V →（按设置）投递回车 → 延时还原剪贴板。
2. 浮层是 `.nonactivatingPanel`，**不得激活本 App**，否则原输入框丢失焦点。
3. 模拟按键受 TCC 管控：入口处用 `CGPreflightPostEventAccess()` 检查，无权限时引导去系统设置，不要静默失败。
4. Bundle ID `com.cacr92.quickreply`，`LSUIElement=true`；数据位于 `~/Library/Application Support/com.cacr92.quickreply/phrases.json`（原子写入，损坏时备份 `.corrupt` 并重建示例数据）。
5. 签名固定为自签名证书 `QuickReply Self-Signed`（`Scripts/setup-signing.sh` 创建）：TCC 授权锚定证书而非 cdhash，重建后辅助功能授权保持有效。不要退回 ad-hoc 签名，否则每次重建授权都会失效。

## 代码约定

- 4 空格缩进（`.swift-format` 强制），标识符与代码注释用英文，UI 文案用中文。
- 避免不必要的强制解包；系统弹窗逻辑留在 View 层，ViewModel 不弹窗（便于测试）。
- 注释只写代码本身看不出的「为什么」，一行即可。
- 修改共享代码前先全文搜索其调用方，从根因处改一次。
- 新增第三方依赖前必须对照「第一原则」；能用系统框架解决的不加库。

## 测试要求

- 框架固定为 **Swift Testing**，不新增 XCTest。
- 新增或修改非平凡逻辑（分支、解析、存储、搜索、时序参数）必须带测试。
- **测试必须与生产完全隔离**：只使用临时目录、独立 UserDefaults suite、私有 NSPasteboard 和注入的临时 `phrases.json`；不得启动、退出或替换 `/Applications/QuickReply.app`，不得读写 `~/Library/Application Support/com.cacr92.quickreply` 下的真实数据。
- 需要 UI 目视验证时，在测试进程内用注入的临时数据离屏渲染（`NSHostingView`）完成；不得为验证而启动、退出或替换用户正在使用的生产实例，也不得让验证进程读写真实数据目录；临时数据用完即删。
- 新增持有 Timer / 监听 / observer / 状态栏项 / 窗口的对象时，必须在 `MemoryTests.swift` 补「释放即销毁」测试。
- 提交门槛：`swift format lint` 零告警 + `swift test` 全绿。

## 提交与协作规则

- 分支 `main`，远端 `origin` = https://github.com/cacr92/QuickReply，保持本地与远端一致。
- 提交信息用中文、Conventional Commits 前缀：`feat:` `fix:` `refactor:` `test:` `docs:` `chore:`。
- 不提交 `.build/`、`build/`、`dist/`、`.DS_Store`、任何密钥或本地配置。
- 不要在未运行测试的情况下声称改动完成；涉及权限、热键、焦点行为的改动需在回复中注明「需人工验证」的部分。
