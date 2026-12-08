# QuickReply — 项目规则（供 AI 与开发者参考）

macOS 菜单栏快捷短语工具：点菜单栏或按全局热键唤起搜索浮层，把常用短语填入**当前焦点输入框**。Swift + SwiftUI/AppKit，macOS 14+。

## 常用命令

```bash
swift build                 # 编译
swift test                  # 运行全部测试（提交前必须全绿）
./build.sh                  # 打包 build/QuickReply.app（release + ad-hoc 签名）
open build/QuickReply.app   # 启动（菜单栏图标，无 Dock 图标）
```

## 工程结构

- `Sources/QuickReplyCore/` — 纯逻辑，**不依赖 AppKit UI**，全部可单测：短语模型与存储（PhraseStore）、模板引擎（TemplateEngine）、拼音/子序列搜索（FuzzySearch）、剪贴板备份（PasteboardBackup）。
- `Sources/QuickReply/` — 可执行目标，AppKit/SwiftUI 组装层：App（Coordinator/AppDelegate/SettingsStore/HotKeys）、MenuBar（StatusBar/FloatingPanel/PanelController）、Features（Peek/Manager/Settings 的 View + ViewModel）、Services（PasteService/ClipboardHistory）。
- `Tests/QuickReplyCoreTests/` — Core 的 Swift Testing 测试；`Tests/QuickReplyAppTests/` — 可执行目标测试（`@testable import QuickReply`）与共享 fixture（`TestSupport`）。

原则：**业务逻辑优先放 QuickReplyCore 或 ViewModel**（可注入依赖、可测试）；View 只做展示与系统弹窗（NSAlert/NSOpenPanel）。新增能力先查平台框架与已有依赖，不要从零手写。

## 依赖与平台框架（优先使用成熟方案）

- 全局热键：**KeyboardShortcuts**（sindresorhus）——`KeyboardShortcuts.Recorder` 做录制 UI，`onKeyUp(for:)` 监听，默认 ⌥⌘Space。**不要**再手写 Carbon `RegisterEventHotKey`。
- 填入：NSPasteboard 备份/还原 + `CGEvent` 模拟 ⌘V（这是唯一可靠的全 App 填入方式，需要辅助功能权限）。
- 登录启动：SMAppService。拼音转换：`CFStringTransform`。
- 新增第三方依赖需谨慎：能用系统框架解决的不加库；加库时在 `Package.swift` 声明并提交 `Package.resolved`。

## 关键行为约束（改动前必须理解，破坏会导致功能不可用）

1. **填入时序**：隐藏浮层 → 等待约 120ms（让焦点回到原 App）→ 备份并写入剪贴板 → 投递 ⌘V →（按设置）投递回车 → 延时还原剪贴板。顺序不可调换。
2. 浮层是 `.nonactivatingPanel`，**不得激活本 App**，否则原输入框丢失焦点。
3. 模拟按键受 TCC 管控：入口处用 `CGPreflightPostEventAccess()` 检查，无权限时引导去系统设置，不要静默失败。
4. Bundle ID `com.cacr92.quickreply`，`LSUIElement=true`；数据位于 `~/Library/Application Support/com.cacr92.quickreply/phrases.json`（原子写入，损坏时备份 `.corrupt` 并重建示例数据）。
5. ad-hoc 签名：**重新构建后辅助功能授权可能失效**，属预期行为，文档中需保留此提示。

## 代码约定

- Swift 5 语言模式（tools-version 5.9），4 空格缩进；标识符与代码注释用英文，UI 文案用中文。
- 避免不必要的强制解包；系统弹窗逻辑留在 View 层，ViewModel 不弹窗（便于测试）。
- 注释只写代码本身看不出的「为什么」，一行即可。
- 修改共享代码前先全文搜索其调用方，从根因处改一次。

## 测试

- 使用 **Swift Testing**（`import Testing`，`@Test`/`#expect`/`#require`），不要新增 XCTest 用例。
- 新增或修改非平凡逻辑（分支、解析、存储、搜索、时序参数）必须带测试；测试用临时目录/独立 UserDefaults suite/私有 NSPasteboard 隔离，不碰真实用户数据。
- `swift test` 全绿才允许提交。

## Git

- 分支 `main`，远端 `origin` = https://github.com/cacr92/QuickReply，保持本地与远端一致。
- 提交信息用中文、Conventional Commits 前缀：`feat:` `fix:` `refactor:` `test:` `docs:` `chore:`。
- 不提交 `.build/`、`build/`、`.DS_Store`、任何密钥或本地配置。
