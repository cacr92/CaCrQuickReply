# 妙语（QuickReply）— Swift 技术栈架构与功能方案

平台：**macOS 14+** ｜ 技术栈：**Swift + SwiftUI/AppKit 混合** ｜ 形态：菜单栏常驻工具

## 1. 定位

一个菜单栏小工具：点一下（或按全局热键），就把存好的常用短语填进**当前焦点所在的输入框**——微信、浏览器、任意原生应用，无需切窗口。

## 2. 技术选型

| 模块 | 选型 | 说明 |
|---|---|---|
| 菜单栏 | AppKit `NSStatusItem` | 左键弹浮层、右键弹菜单。不用 SwiftUI `MenuBarExtra`：它没有公开 API 程序化弹出窗口，全局热键唤起时会卡住；键盘焦点控制也不如自建面板可控 |
| 浮层 UI | 无边框 `NSPanel` + SwiftUI（`NSHostingView`） | AppKit 负责窗口行为（定位/焦点/收起），SwiftUI 写内容 |
| 管理窗口 | SwiftUI + 标准 NSWindow | |
| 填入 | `NSPasteboard` + `CGEventPost` | 剪贴板 + 模拟 ⌘V；**需要"辅助功能"权限**（见 5.2） |
| 全局热键 | Carbon `RegisterEventHotKey` | 系统级热键不需要权限；量小直接封装（或用 MASShortcut） |
| 存储 | Codable + JSON 文件 | 数据量小，不上 SwiftData / Core Data |
| 设置存储 | `UserDefaults` | 热键、开关类少量数据 |
| 登录启动 | `SMAppService.mainApp` | macOS 13+ 系统 API |
| 最低系统 | macOS 14 | 换取 `.onKeyPress` 等 API，键盘导航实现更简单 |
| 分发 | Developer ID 签名 + 公证（DMG） | 见第 6 节 |

## 3. 总体架构

```
UI 层（SwiftUI）
├─ PeekView          搜索浮层：搜索框 + 分组筛选 + 结果列表 + 键盘导航
├─ ManagerView       短语管理窗口
└─ SettingsView      设置

窗口 / 交互层（AppKit）
├─ StatusBarController   NSStatusItem：左键→浮层，右键→菜单
├─ PanelController       NSPanel：定位、显示、失焦收起
└─ HotKeyManager         全局热键注册与回调

服务层
├─ PhraseStore           短语 CRUD + JSON 持久化（ObservableObject）
├─ PasteService          填入核心：备份剪贴板 → 写入 → ⌘V → 还原
├─ TemplateEngine        {变量} 展开
└─ ClipboardHistory      剪贴板历史（changeCount 轮询）

模型层
└─ Phrase
```

依赖方向单向：UI 观察 `PhraseStore`；`PeekViewModel` 调用 `PasteService`；`PanelController` 只负责窗口，不碰数据。

## 4. 交互设计

### 4.1 菜单栏

- 图标：SF Symbol 模板图（如 `text.bubble`），自动适配深浅色和选中态
- **左键点击：切换搜索浮层**；**右键点击：菜单**（管理短语… / 设置… / 退出）
- 浮层定位：水平居中对齐图标，垂直贴图标下缘；多显示器取图标所在屏，靠近屏幕边缘时自动收进屏幕内

### 4.2 搜索浮层（核心交互）

- 约 400×440pt，圆角 + 毛玻璃材质（`.ultraThinMaterial`）
- 结构：搜索框（弹出即聚焦）→ 分组筛选条（全部 / 收藏 / 最近 / 各分组）→ 结果列表 → 底部快捷键提示（↑↓ 选择 · ↵ 填入 · esc 关闭）
- 键盘：↑↓ 选择、回车填入、Esc 收起；输入即过滤
- 鼠标：单击填入；右键菜单可编辑 / 删除
- 失焦或点击面板外部自动收起
- 排序：收藏 > 最近使用 > 默认顺序；搜索时按匹配度

### 4.3 管理窗口

- 左侧分组列表 + 右侧短语列表；顶部搜索
- 增删改、拖拽排序、收藏切换
- 编辑表单：标题、内容（多行）、分组、填入后回车开关
- 导入 / 导出入口

### 4.4 设置窗口

- 全局热键录制（显示当前键位，冲突提示）
- "填入后回车"默认值、是否还原剪贴板、还原延迟
- 登录时启动开关
- 数据：导入、导出、清空
- 权限状态与重新授权引导

## 5. 核心机制：填入当前输入框

### 5.1 填入流程（顺序和时序决定成败）

1. 浮层中选中短语 → `orderOut` 收起浮层（**必须先收起再模拟按键**，否则 ⌘V 贴进的是浮层自己的搜索框）
2. 浮层使用非激活面板（App 从未激活），收起后焦点自动回到上一个应用；保险起见等待 ~100ms
3. 备份系统剪贴板全部内容（逐 item、逐类型保存 Data）
4. 写入短语文本
5. `CGEventPost` 模拟 ⌘V（V 键 keycode 9 + `maskCommand`，发到 `.cghidEventTap`）
6. 若短语开启"填入后回车"：等 ~50ms 再模拟 Return（keycode 36），实现一键发送
7. 等 ~200ms 还原剪贴板原内容（用户无感）
8. 更新短语的 `lastUsedAt` / `useCount`

### 5.2 权限（重要，且更正之前的说法）

- macOS 10.15+ 对**合成事件**有 TCC 管控：模拟 ⌘V **需要"辅助功能"权限**（Post Event Access）。可用 `CGPreflightPostEventAccess()` 检测、`CGRequestPostEventAccess()` 触发请求。
  - 更正：之前 Tauri 方案里写"CGEvent 注入不需要辅助功能权限"是不准确的。
- 全局热键（Carbon）**不需要**任何权限；剪贴板读写也不需要。
- **首次使用引导**：检测权限 → 弹说明 → 一键打开"系统设置 → 隐私与安全性 → 辅助功能" → 授权后恢复。没做好引导，用户会以为"点了没反应"。
- 开发期注意：更换构建/签名后 TCC 授权可能失效，需要重新授权，属正常现象。

### 5.3 为什么不用 AX 直接写控件值

AX 可以设置焦点输入框的值，但各应用（尤其 Web 内容）支持参差，且同样要辅助功能权限。**粘贴是兼容性最好的通用路径**；AX 留作个别应用不响应 ⌘V 时的兜底（v3）。

### 5.4 已知边界

- 剪贴板被覆盖的窗口期约 200ms：还原太早，响应慢的应用会粘贴失败；太晚用户能感知。做成常量，设置里可调
- 少数不响应 ⌘V 的控件（个别游戏、特殊终端）：v3 可用 CGEvent 直接输入 Unicode 字符兜底
- 若用户同时开着第三方剪贴板管理器，可能记录到一条短语（概率低，不做处理）

## 6. 权限、分发与系统集成

- 打包：Developer ID 签名 + 公证 + DMG；自动更新用 Sparkle（可选，v2）
- 不显示 Dock 图标：Info.plist `LSUIElement=YES`（或 `NSApp.setActivationPolicy(.accessory)`）
- 登录启动：`SMAppService.mainApp`
- App Store：需要辅助功能权限和事件注入的工具上架限制多，**建议直接分发，一期不做上架**

## 7. 功能规划

### v1 核心（先做，形成闭环）

1. 菜单栏常驻：左键浮层、右键菜单
2. 搜索浮层：模糊匹配（标题 + 内容），全键盘操作
3. 一键填入：剪贴板 + 粘贴 + 还原；支持多行；每条可选"填入后回车"
4. 首次权限引导
5. 短语管理窗口：增删改查、分组、收藏、拖拽排序
6. 本地 JSON 存储，改动即存，原子写入

### v2 增强（真正方便的）

1. **全局热键**唤起浮层（默认 ⌥⌘Space，可录制修改，冲突检测）——比点菜单栏更快，是快捷短语的灵魂
2. **变量模板**：`{date}` `{time}` `{clipboard}`，自定义 `{变量}` 填入时弹小表单（如 `{称呼}，您的订单已发出`）
3. **剪贴板历史**：轮询 `changeCount` 记录最近 N 条，浮层可搜可回填（复用同一填入逻辑）
4. **拼音 / 首字母搜索**：`CFStringTransform` 转拼音建立索引，打 `nh` 能找到"您好"——对中文用户是刚需
5. 最近使用 / 使用频率排序
6. 导入导出（JSON + 纯文本按行导入）
7. 登录时启动（SMAppService）

### v3 可选（想清楚再做）

1. 文本缩写自动展开（打字 `;gw` 自动替换成短语）——需要全局键盘监听（Input Monitoring/辅助功能），复杂度和风险都高，慎做
2. AX 兜底填入
3. iCloud 同步、多设备
4. 图片 / 富文本短语

## 8. 数据模型与存储

```swift
struct Phrase: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String            // 显示名；为空时用 content 前 20 字
    var content: String          // 填入文本，支持多行与 {变量}
    var group: String?           // 分组
    var isFavorite: Bool
    var pressEnterAfter: Bool    // 填入后回车
    var sortOrder: Int
    var createdAt: Date
    var lastUsedAt: Date?
    var useCount: Int
}
```

- 存储路径：`~/Library/Application Support/<bundle id>/phrases.json`
- 全量读写；`JSONEncoder(.prettyPrinted, .sortedKeys)`，`Data.write(to:options:.atomic)`
- 设置项走 `UserDefaults`

## 9. 工程结构

```
QuickReply/
├── App/
│   ├── QuickReplyApp.swift        @main
│   └── AppDelegate.swift          启动装配、状态栏初始化
├── MenuBar/
│   ├── StatusBarController.swift  NSStatusItem 与点击分流
│   ├── PanelController.swift      NSPanel 定位/显隐/失焦收起
│   └── HotKeyManager.swift        Carbon 热键封装
├── Services/
│   ├── PhraseStore.swift
│   ├── PasteService.swift
│   ├── TemplateEngine.swift
│   └── ClipboardHistory.swift
├── Features/
│   ├── Peek/                      PeekView.swift + PeekViewModel.swift
│   ├── Manager/                   ManagerView.swift + ManagerViewModel.swift
│   └── Settings/                  SettingsView.swift
├── Models/
│   └── Phrase.swift
└── Resources/                     Assets.xcassets（菜单栏图标）
```

## 10. 风险与注意

1. **辅助功能权限是最大上手门槛**：必须做好首次引导和状态提示，否则用户点了没反应
2. **剪贴板还原时序**：不同应用响应速度差异大，200ms 为经验值，做成常量/可调
3. **全局热键冲突**：注册失败必须提示并允许重设
4. **TCC 授权绑定签名**：更换构建/签名后需重新授权
5. **Carbon API 已废弃但可用**：功能稳定，若未来受限可切 MASShortcut（同一套底层）
6. **浮层先收再贴**：忘记这步会把内容贴进自己的搜索框，是这类工具最常见的 bug
7. App Store 上架限制多，v1 明确直发 DMG

## 11. 落地顺序

1. 骨架：空工程 + 菜单栏图标 + 浮层弹出/收起 + 隐藏 Dock 图标（1 天量级）
2. 数据：`Phrase` + `PhraseStore` + 管理窗口 CRUD
3. 填入：`PasteService` + 权限引导 + 浮层搜索/键盘导航——**先跑通"点选 → 贴进微信"的核心闭环**
4. 打磨：设置窗口、导入导出、右键菜单
5. 增强：全局热键、变量模板、剪贴板历史、拼音搜索、登录启动

## 12. 测试要点

- 单元测试：
  - `PhraseStore`：编解码 roundtrip、原子写、分组增删
  - `TemplateEngine`：变量替换（含 `{clipboard}`、未知变量、多变量）
- 手动验收清单：微信 / Safari 网页输入框 / 备忘录 / 全屏应用 / 中文输入法激活状态 / 多显示器各屏 / 剪贴板是否被还原
- `PasteService` 的"备份/还原/组装内容"逻辑与 CGEvent 发送分离，前者可单测
