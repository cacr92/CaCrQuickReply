# CaCrQuickReply — 项目规则

本文件是仓库**唯一的**代理规则文件（AGENTS.md 标准），面向 Codex 等所有编码代理。直接编辑本文件即可，无需与其他文件同步。

## 项目概述

CaCrQuickReply 是一个 macOS 菜单栏快捷短语工具：点菜单栏图标或按全局热键（默认 ⌃⌥Space）唤起搜索浮层，把常用短语填入**当前焦点所在的输入框**；同时支持区域截图、长截图与截图标注。技术栈：Swift + SwiftUI/AppKit，SwiftPM（根清单 tools-version 5.9、Swift 5 语言模式；依赖清单要求 Swift 6.4+ 工具链），最低 macOS 15。无 Xcode 工程文件，全部通过命令行构建。

## 支持平台与架构

- 本项目仅支持搭载 Apple 芯片的 Mac（ARM64，工具链标识 `arm64`），最低 macOS 15。开发、代码审查、构建、Swift Testing、诊断、性能测量、虚拟机验收和 CI 的 macOS 任务只需验证原生 `arm64`。
- Release 只交付 `arm64` 应用、对应的 DMG 和 Sparkle 更新包。无需维护 Intel Mac（`x86_64`）、Rosetta 或 Universal 2 的兼容路径、测试矩阵和发布产物。发布前用 `xcrun lipo -archs build/CaCrQuickReply.app/Contents/MacOS/CaCrQuickReply` 核对主程序只包含 `arm64`。保留供应商提供的已签名依赖原件。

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
| 虚拟机 UI 端到端 | XCUITest（Xcode 官方 UI 自动化），工程由 XcodeGen 生成、不入库 | 手写 CGEvent/AXUIElement/AppleScript 脚本驱动 UI |
| 测试中的时间控制 | CombineSchedulers `TestScheduler`（`DispatchQueue.test`） | 真实 `sleep`/等待、手写调度记录器 |
| UI 离屏渲染 | 系统 `NSHostingView` + `cacheDisplay` | 启动生产实例做 UI 验证 |
| 格式 / 静态检查 | Apple 官方 `swift format`（配置见 `.swift-format`） | 未格式化的提交、自写 lint 脚本 |
| 持久化 | Codable + JSON 原子写入 | 手写解析器 |
| Excel 导入 | CoreXLSX + ZIPFoundation + XMLCoder | 手写 zip 解压 / XML 解析 |
| 填入 | NSPasteboard 直接写入 + CGEvent 模拟 ⌘V | 轮询焦点控件等不可靠方案 |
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
./Scripts/check.sh                             # 提交门槛：严格格式检查 + 构建 + 全部 Swift Testing（宿主机离屏）
./Scripts/check.sh --coverage                  # 同上，并生成覆盖率（行覆盖 ≥65%，MIN_COVERAGE 可调）
cacr-build run -- swift build                  # 编译
swift format lint --strict --recursive Sources Tests UITests   # 格式检查（提交前必须零输出）
cacr-build run -- swift test                   # 仅 Swift Testing，禁止占用桌面
./Scripts/ui-test.sh --setup                   # 准备 Tart、Xcode 镜像及隔离的虚拟键盘依赖
./Scripts/ui-test.sh --list                    # 仅列出当前工作区的用例，不开机
./Scripts/ui-test.sh                           # 共享测试机内全量 XCUITest
./Scripts/test-all.sh                          # 宿主机检查和覆盖率 + 虚拟机全量 XCUITest
./Scripts/ui-test.sh testPeekFavoriteFilterShowsFavoritesOnly   # 只跑本次改动相关的 XCUITest 用例（开发迭代用）
./build.sh debug                               # 开发版 .app（debug 配置，功能测试用）→ build/CaCrQuickReply.app
./build.sh                                     # release 版 .app → build/CaCrQuickReply.app
./Scripts/package.sh                           # 生产安装包（release + DMG + Sparkle 更新 zip）→ dist/
open build/CaCrQuickReply.app                      # 启动（菜单栏图标，无 Dock 图标）

# 修改 Swift 代码后统一格式：
swift format --in-place --recursive Sources Tests UITests
```

依赖只有 KeyboardShortcuts、CoreXLSX、ZIPFoundation（限制 Excel 解压体积）、XMLCoder（补读 Excel 单元格中的分段富文本）、CombineSchedulers（时间调度抽象，测试用 `TestScheduler` 驱动虚拟时间）与 Sparkle（自动更新，binaryTarget），首次构建由 SwiftPM 自动解析（combine-schedulers 1.2.2 与 KeyboardShortcuts 3.1 的清单要求 Swift 6.4+ 工具链，需 Xcode 27 或对应命令行工具）。截图与标注实现已内化为本项目源码，位于 `Sources/QuickReply/Screenshot/Capture|Annotation`（改编自 [Capso](https://github.com/lzhgus/Capso)，MIT；许可与来源见 `THIRD_PARTY_NOTICES.md` 与 `CAPSO-LICENSE.txt`），直接维护、可自由修改，不再以外部包形式引入。XcodeGen 只在宿主机的独立构建目录中生成 XCUITest 工程（`brew install xcodegen`），不是运行时依赖。本机 `Scripts/check.sh`、`build.sh` 和 `Scripts/package.sh` 通过 `Scripts/swift-workspace.sh` 统一进入 `cacr-build` 调度，嵌套调用复用当前名额与 SwiftPM 目录。使用同一组构建参数和 `--show-bin-path` 获取产品目录，禁止写死 `.build/debug` 或 `.build/release`。未安装调度器的 CI 沿用 SwiftPM 默认目录。`.build/`、`build/` 与 `dist/` 均已 gitignore。

### 诊断工具与性能验证

- 统一通过 `./Scripts/check.sh --diagnostic <模式>` 运行。宿主机使用既有 `cacr-build` 调度、SwiftPM 锁定依赖和本工作树缓存。`all` 依次运行常规诊断，任何一项失败都要记录并保留失败状态。常规检查、覆盖率和真实窗口验收分别按原有入口执行。
- `asan` 检查越界和释放后访问，`tsan` 检查并发读写。两者分别编译和执行完整 Swift Testing，每个测试包都要核对实际链接的诊断运行库。不得合并启用、与覆盖率叠加、设置抑制或跳过不兼容的测试。需要进程隔离的系统服务菜单断言放在 `QuickReplyMenuTests` 中，由 SwiftPM 启动，避免二次启动子进程时运行库加载过晚。
- 内存所有权、图像与字节缓冲区、原生桥接变更重点跑 `asan` 和内存释放测试。队列、异步取消、存储及跨线程回调变更重点跑 `tsan` 与 `actors`。后者开启 actor 隔离和独占访问运行期检查。`strict` 单独评估 Swift 5 语言模式下的完整并发诊断，逐项区分项目与依赖的报告，不得通过关闭检查、放宽隔离或添加无依据的 `@unchecked Sendable` 消除警告。
- `malloc` 开启分配前后填充和大块内存保护页。`guard-malloc` 与 `leaks` 分别在隔离的 Core 用例中检查堆访问和退出泄漏，`zombies` 检查菜单和对象释放路径。按实际测试范围报告。引用释放断言、ASan 与泄漏检测各自保留。
- `static` 使用 Apple `swift format`、SwiftLint 缺陷规则、ShellCheck、actionlint、系统 plist 检查、现有依赖与调度器测试。更新 Xcode 或 XcodeGen 后核对测试包、工具路径、生成清单及原始诊断。投递虚拟机前必须确认 Main Thread Checker 和 Thread Performance Checker 已启用，缺失任一项就停止投递。不得用关闭运行时检查或过滤日志的方式通过验收。
- `performance` 用独立的 `QuickReplyBenchmarks` 目标调用项目的真实实现，在无 Sanitizer、覆盖率和堆诊断插桩的 Release 下运行固定合成数据，先验证结果，再比较预热后的中位数与 P95。跨版本比较要保持工具链、机器、输入、采样规模与负载相近，说明测量对象和波动。不得仅凭功能测试通过或单次计时宣称性能最优。`profile` 单独使用 Instruments Time Profiler，仅启动本次离屏测试，使用 `--no-prompt`，不得附加到现有进程、采集整机或触发授权。
- 所有诊断只作用于测试，不得把运行库、环境变量或测试标记带入发版产物。Swift 目标不使用只适用于 C 系语言的 UBSan。引入自有 C、C++ 或 Objective-C 代码时重新评估。缺少工具、运行器未真正执行、警告、崩溃、跳过和资源限制须逐项说明，未完成的检查不得算作通过。

### 测试不得占用用户桌面

- 所有工作区和自动化代理统一使用以上入口。宿主机仅做构建、Swift Testing、离屏渲染和虚拟机调度。禁止在用户桌面运行 XCUITest、直接执行 `xcodebuild test`、打开测试 App 或用桌面自动化替代。禁止移动系统指针、抢焦点、占用系统剪贴板、切换输入法或要求用户暂停操作。
- 真实窗口、菜单、焦点、拖拽和系统控件由 `Scripts/ui-test.sh` 调度到后台的共享 macOS 测试机。Apple 芯片宿主机需要 Xcode、XcodeGen 和 uv。缺少工具由代理安装，首次用 `--setup` 准备固定版本的 Tart、镜像与虚拟键盘依赖（独立的 Python 3.12 环境和 vncdotool 2.0.0）。固定用户数据目录为 `~/Library/Application Support/macOS-TestVM`，本机指向 `/Volumes/data/macOS-TestVM`，不得按项目另设根目录。禁止复用用户日常工作的虚拟机、共享宿主机剪贴板或挂载用户目录。
- **跨项目复用**。快捷回复 `cacrquickreply` 和看图软件 `cacrframeisle` 使用 `macos-test-runner` 与 `run.lock`。配方桌面版、鸿蒙、Web 和官网使用 `macos-test-runner-2` 与 `run-2.lock`。同机串行，两机并行。两台工作机均保存在用户数据目录，从 `macos-xcode-27.3-base` 本地克隆。禁止在基础镜像上执行任务、使用同一套机器身份、另行下载或按工作区改锁。基础调度器源码为 `Scripts/macos_test_vm.py`。本机界面验收优先使用 `~/.local/bin/macos-test-vm` 的共享队列，校验数据目录和项目路由。同步安装输入规则时保留本机资源调度和维护能力。修改后运行 `/usr/bin/python3 -B Scripts/test_macos_test_vm.py` 和 `cacr-build run -- swift test --filter UITestIsolationTests`，核对各工作机、锁、项目标识与回传结果。
- **按项目隔离**。本项目的任务标识为 `cacrquickreply`。不同项目使用独立的标识、测试 App、签名、数据、缓存和结果目录，任务目录每次重新生成。不得清理其他项目的文件、停止其他任务或绕过队列。共享机仅运行可信代码。修改通用入口后要同步安装并用独立示例验证跨项目调用及成果回传。
- `Scripts/ui_vm.py` 在进入宿主机构建队列前冻结当前工作区的 Swift 源码、测试、工程配置、依赖锁和构建及验收脚本，包含未提交修改。用例选择、`Scripts/ui-test-build.sh` 和最终复核均使用这份快照。宿主机通过 `cacr-build` 取得名额后校验 `source.sha256`，再解析锁定依赖、生成工程和构建测试目标。结果目录中的 `host-source.sha256` 记录宿主机输入，`source.sha256` 记录随后投递的虚拟机运行包。将测试 App、Runner、运行清单和必要脚本按 `tests.sha256` 冻结。宿主机构建名额最多等待 3 小时，超时不投递。释放构建锁后再排队，客户机复核摘要，只执行 `test-without-building`，不编译或安装依赖。密钥、宿主机签名身份、正式数据、Git 目录均不得传入。客户机独立签名，构建产物放在客户机内置磁盘，测试前执行 `lsregister -f`，仅在日志明确显示 XCUITest 启动卡死、没有用例启动或断言失败的记录，且从首轮 `.xcresult` 成功导出的测试树证实未执行用例时，允许重试一次。缺少证据时保留首轮并失败。虚拟机自身启动报 `VZErrorDomain Code=1` 时，调度器在传送任何输入前确认进程退出且工作机已停止，最多重新启动一次。不得因断言失败而重试。
- 环境缺失、客户机未就绪、结果不完整、有 Xcode 构建或运行时警告均须失败并由代理排查，禁止回退到用户桌面。默认结果留在 `/Volumes/data/CaCrBuild/tmp/<构建编号>/reports/` 的独立目录。核对用例清单、`summary.json`、日志及 `.xcresult`，逐项报告跳过、失败和未执行。只有完整通过才算验收完成。不得要求用户手工操作或补验。

### 虚拟机热键验收

- 仅当选中热键用例时开启本次后台实例的虚拟键盘。始终保留 `--no-graphics`、`--no-clipboard` 等隔离参数。只从本次 Tart 进程解析一次性回环地址。禁止连接现有桌面、打开图形客户端、在日志、参数或结果中保存连接口令。其他项目和非热键测试默认不开通道。
- 只接受当前用例按顺序发出的指定活动。搜索浮层用 `⌃⌥⌘K` 检查全局响应。短语和设置两处录制器都须先确认进入录制状态，再用同一组合键检查冲突提示。截图用 `⌃⌥⌘X` 两次，分别验证选区快捷栏关闭与右键取消。四个用例共五次输入，通道故障、漏发、越界或重复请求必须失败。
- 更新系统、Tart 或键盘库后，以虚拟机里录制器的实际显示和界面结果校准映射。Tart 2.43 在当前 macOS 中将 `Alt` 映射为 Command、`Meta` 映射为 Option，`Super` 被忽略。曾因使用 `Super` 导致录制器只收到 `⌃⌘K`。不得为修复映射改动正式快捷键或申请输入权限。

### 隔离测试排错与防回归

| 现象或改动 | 先检查什么、怎样修复 |
| --- | --- |
| 本机突然切换焦点、出现菜单栏图标或快捷键冲突 | 检查测试有没有调用 `Coordinator.start()`、`NSApp.activate`、`makeKeyAndOrderFront` 或注册系统热键。只用 `wireFlows()`、`TestSupport.offscreenPresentation()`、未安装的按钮和内存里的回调。离屏断言还要确认窗口始终不可见、未成为键盘焦点。先显示再隐藏仍会打断用户。 |
| 新增点击、拖拽、文本输入或填入用例 | 分开验证事件处理和系统交互。离屏 `NSEvent` 直接传给处理函数，填入检查私有剪贴板内容和按键记录。真实点击、拖拽交给虚拟机。不得向宿主机事件队列投递，也不得临时备份再恢复用户剪贴板。 |
| 导入或导出菜单项高亮，文件面板没有出现 | 用 `xcrun xcresulttool export attachments --test-id` 取出该用例的控件树和录像。仅导出失败附件可能漏掉它们。把查询限制在对应菜单按钮下，等待菜单项可点击，再用 XCUITest 点击该项中心。分别验证菜单消失、系统文件面板出现和取消后关闭，禁止盲目二次点击或重跑掩盖失败。 |
| 排队后提示缺少新源文件，工程清单与编译输入不一致 | 入队前一次性打包源码、配置和测试，计算并记录 `source.sha256`。不能先列文件、等队列空闲后再读工作树。遇到工作树后续变更，要用新快照重新验证对应版本。 |
| 虚拟机忙、启动慢或连接中断 | 查看本次 `vm.log`，核对用户数据目录下的组内锁和登录会话，旧 `MACOS_TEST_VM_HOME` 如指向其他位置会被拒绝。等待队列，禁止并发接管、强停其他任务或绕开脚本直跑。保留脚本、Runner 和测试版 App 各自的虚拟机校验。环境变量不能代替硬件型号检查。 |
| 首次准备镜像报 `BlobDigestMismatch` | 核对存储空间和下载是否完整，按 `Scripts/macos_test_vm.py` 固定的镜像摘要重新获取损坏的层。分段下载后要核对清单、各层和解压数据，再从校验通过的基镜像克隆工作虚拟机。禁止跳过校验、把本地计算值改成期望值或用浮动版本替换固定镜像。 |
| 解析依赖卡住、版本不一致 | 在宿主机核对 `Package.resolved`、`UITests/project.yml`、构建日志及该工作树的 SwiftPM 缓存。`Scripts/ui_packages.py` 按来源和锁定提交复用依赖，Sparkle 压缩包还须符合该提交清单中的 SHA-256。不得删除锁文件、放宽版本或把宿主机凭据拷入客户机。 |
| XcodeGen 提示 `No "base" settings found` 或编译报 `Module name "" is not a valid identifier` | 检查 `Scripts/ui-test-build.sh` 调用的宿主机 XcodeGen。保留同一版本的 `tools/bin/xcodegen` 和 `tools/share/xcodegen/SettingPresets` 相对位置，尤其是 `base.yml` 和 `Products/bundle.ui-testing.yml`。只复制可执行文件会漏掉默认配置。修复工具后重新生成工程，禁止改生成物掩盖问题。 |
| 客户机重启后签名卡住，`codesign` 等待钥匙串交互 | 停止本次构建，禁止操作系统弹窗。沿用发布 CI 的临时钥匙串做法，使用客户机独立保存的测试身份，只在本次临时钥匙串中配置签名。先对临时副本试签并校验，再签名并校验已编译的 App 与 Runner。退出时恢复客户机原有搜索列表、删除临时钥匙串。不得向宿主机取证书、修改登录钥匙串或回退到临时签名。 |
| Xcode 报布局冲突或 SwiftUI 更新期间发布状态 | 先按首条约束查初始尺寸。截图快捷栏即使隐藏也要在加入父视图前设置 `fittingSize`。管理页列表先写入本地选中状态，在 `onChange` 中同步模型，检查程序选中、行点击和状态提示。禁止关闭诊断、降低约束优先级或只清除重复输出。 |
| XCUITest 查询时出现 Security 主线程警告 | 对照运行时归档里的查询时间和 `sharedfilelist`。AppKit 会在菜单的辅助功能树中额外插入系统 Apple 菜单，XCTest 抓取快照时可能同步解析其他应用的最近使用记录。仅在 `QUICKREPLY_UI_TEST` 构建中将主菜单的辅助功能子项限定为应用自己的 `mainMenu.items`，同时验证应用、编辑、窗口三个菜单及状态栏操作。不要过滤所有菜单栏或把所有查询改成只找下级控件，状态菜单和顶层截图窗口会漏掉。正式版不得裁剪辅助功能树。 |
| 录制器或填入对话框出现线程优先级警告 | 在对应客户机系统上符号化调用栈。系统「服务」子菜单会在 XCTest 快照期间触发 AppKit 的数据识别和外部服务扫描，表现为 `_getDataDetectorsScanner` 等待。测试版保留菜单结构，不把子菜单交给系统自动填充。普通构建必须继续注册 `NSApp.servicesMenu`，用 `QuickReplyMenuTests` 的独立进程验证菜单身份。仅在主线程执行也可能读到其他用例的进程级菜单。不要修改业务线程优先级、关闭线程检查或屏蔽系统日志。 |
| 控制台报告 `_NSGlassEffectWindow` 不可成为键盘焦点 | macOS 27.3.0 的 AppKit 在排列菜单及对话框时会对装饰窗口调用 `makeKey`。仅虚拟机测试目标编入 `UITests/Support/GlassWindowFocus.swift`，在该系统版本、确切类及继承实现均匹配时，阻止对 `canBecomeKey == false` 的该类实例提出无效请求。禁止替换全局 `NSWindow` 方法、放宽到业务窗口、改动正式应用或过滤日志。升级镜像先在无兼容处理的环境复测，复核菜单、对话框、快捷键和原始输出，确认系统修复后删除此处理。 |
| 启动时出现 `[WarnOnce]` 布局重入 | 先对照日志时间和调用栈。macOS 27.3.0 状态栏窗口初始高度可能为零，内容尺寸通知在布局中同步触发 `setFrame`。预设按钮尺寸、强制布局、改窗口最小高度均不能稳定解决。仅在虚拟机测试版使用 `UITests/Support/StatusBarResize.swift`，核对版本、类型、继承方法和本应用窗口身份，仅延后高度从零变为内容高度的同步显示请求。下一轮主线程重新核对尺寸，系统已更新时不覆盖。禁止修改全局 `NSWindow` 或 `NSView`。升级镜像后先去掉兼容代码复测。连续冷启动分批执行，核对状态栏可点击、左右键行为和原始日志，单次无警告不足以排除复发。 |
| `warningCount` 为零仍有 `Metadata extraction skipped` | `xcresulttool get build-results` 会漏掉工具的标准输出。还要用 `xcresulttool get log --type build` 保存 `build-log.json`，逐层检查 `subsections` 中的 `commandInvocationDetails.emittedOutput`。测试工程三个目标都不使用 App Intents，仅在 `UITests/project.yml` 设置 `LM_SKIP_METADATA_EXTRACTION`。新增 App Intents 依赖、快捷指令或更新 Xcode 后复核该设置，有实际元数据的目标必须恢复提取并验证。不要引入无用框架、关闭编译警告或过滤输出。 |
| Xcode 统计全绿但日志有警告 | 同时查 `build.json`、`build-log.json`、`guest.log`、`run-*.log`、`console-*.log` 和 `.xcresult`。Xcode 可能只把 AppKit 的警告写进应用标准错误输出，须同时检查 `warning:` 和 `[WarnOnce]` 等标签。新增格式先用原始日志复现检查漏报，再补回归测试。用 `xcresulttool export diagnostics` 导出应用与 Runner 原始输出，失败和启动重试也要收集。成功运行缺少输出时停止验收。一个 `Multiple Runtime Warnings` 节点可能合并数百条诊断。用本次结果的诊断归档、对应构建的符号和触发时的查询定位原因。修改链接路径后用 `otool -l` 核对可执行文件和测试包，避免 SwiftPM 的默认搜索路径重复。 |
| 命令返回成功但结果不全 | SwiftPM 从 `dump-package` 确定测试目标，按 `swift test list --skip-build` 和本轮 xUnit 结果逐包核对完整用例名、最终汇总和失败标记。禁止仅按汇总行数判定通过。XCUITest 将 `expected.json` 与本次 `.xcresult` 的实际用例逐项对照。退出码 `3` 表示有跳过，漏跑、重复、额外执行、构建失败皆判失败。先修复原因再重跑，禁止用上次报告、筛选结果或 CI 覆盖率替代全量结果。 |

修改调度、打包或结果解析时，先在 `UITestIsolationTests` 用临时目录和替身复现，再运行 `./Scripts/test-all.sh` 验证真实客户机。新增测试文件或改变命名时，同时核对 `--list`、传输清单与 XcodeGen 的测试目标，避免新增用例只在源代码中出现。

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

- `Sources/QuickReplyCore/` — 纯逻辑，不依赖 AppKit UI，全部可单测：短语模型与存储（PhraseStore）、模板引擎（TemplateEngine）、拼音/子序列搜索（FuzzySearch）、剪贴板直接写入与隐私标记（PasteboardTransaction、PasteboardMarkers）。
- `Sources/QuickReply/` — 可执行目标，AppKit/SwiftUI 组装层：App（Coordinator/AppDelegate/SettingsStore/HotKeys）、MenuBar（StatusBar/FloatingPanel/PanelController）、Features（Peek/Manager/Settings 的 View + ViewModel）、Services（PasteService/ClipboardHistory）、Screenshot（选区浮层、标注编辑器、长截图 HUD 与流程编排）。
- `Sources/QuickReply/Screenshot/Capture/` — 项目内截图引擎：区域捕获（ScreenCaptureKit）、选区几何、窗口子区域命中（Accessibility）、长截图拼接（Vision 偏移检测）；`Annotation/` — 标注对象模型与渲染器。改编自 Capso（MIT），文件头保留来源注释，可直接修改。
- `Tests/QuickReplyCoreTests/` — Core 的 Swift Testing 测试；`Tests/QuickReplyAppTests/` — 可执行目标测试（`@testable import QuickReply`）、内存测试与共享 fixture（`TestSupport`）。
- `UITests/` — 共享 macOS 测试机中的 XCUITest 端到端测试与 XcodeGen 工程描述 `project.yml`（生成的 `.xcodeproj` 在 `UITests/`，已 gitignore，不入库）；由 `Scripts/ui-test.sh` 驱动。

原则：**业务逻辑优先放 QuickReplyCore 或 ViewModel**（依赖可注入、可测试）；View 只做展示与系统弹窗（NSAlert/NSOpenPanel）。

## 关键行为约束（破坏会导致功能不可用）

1. **填入时序不可调换**：隐藏浮层 → 等待约 120ms（让焦点回到原 App）→ 直接清除剪贴板并写入短语（不备份/不还原旧剪贴板，避免超大剪贴板阻塞填入）→ 投递 ⌘V →（按设置）投递回车。
2. 浮层是 `.nonactivatingPanel`，**不得激活本 App**，否则原输入框丢失焦点。
3. 模拟按键受 TCC 管控：入口用 `CGPreflightPostEventAccess()` 检查，未授权时调用 `CGRequestPostEventAccess()` 并**以它的返回值为准**（preflight 可能滞后），仍拒绝再引导去系统设置，不要静默失败。
4. Bundle ID `com.cacr92.quickreply`，`LSUIElement=true`；数据位于 `~/Library/Application Support/com.cacr92.quickreply/phrases.json`（原子写入，解码失败先将原文件移至带时间戳的 `.corrupt-*` 备份，成功后重建示例数据，读取或备份失败则只读保护）。
5. 签名固定为自签名证书 `QuickReply Self-Signed`（`Scripts/setup-signing.sh` 创建）：TCC 授权锚定证书而非 cdhash，重建后辅助功能授权保持有效。不要退回 ad-hoc 签名，否则每次重建授权都会失效。
6. 截图需要**屏幕录制**权限：入口用 `CGPreflightScreenCaptureAccess()` 检查，失败时调用 `CGRequestScreenCaptureAccess()` 并**以它的返回值为准**（已授权时直接返回 true、不弹框；preflight 可能滞后），仍拒绝再引导去系统设置（授权后需重启应用），不得静默失败。
   - 普通截图和长截图在空闲且权限通过后、打开选区浮层前清空当前剪贴板，取消或只保存文件也不恢复旧内容。复制图片和取字直接写入，保留编码或识别期间新复制的内容，不清空应用内的剪贴板历史。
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
- **虚拟机 UI 端到端固定为 XCUITest**（Apple 官方 UI 自动化框架）：`UITests/` 中的 XCTest 用例只用于驱动真实 App 界面，不得下沉为单元/集成测试。
- XCUITest 工程由 **XcodeGen** 从 `UITests/project.yml` 生成（生成物 `UITests/*.xcodeproj/` 已 gitignore，不入库）。XcodeGen 是**必需的开发依赖**：未安装时先 `brew install xcodegen`，不得以工具缺失为由跳过 UI 测试；运行入口是 `Scripts/ui-test.sh`。
- 延迟/时序用 **CombineSchedulers** 的 `DispatchQueue.test` 推进虚拟时间，禁止 `sleep`、真实等待或手写调度记录器。
- Swift Testing 层的 UI 验证用系统 **`NSHostingView`** 离屏构建、布局并绘制（与生产隔离）；XCUITest 层负责驱动真实窗口与系统交互。
- 测试替身用语言级闭包/轻量 spy，或注入的临时实现；禁止引入代码生成类 mock 框架，禁止自研测试框架、断言库、时钟。
- 禁止手写 CGEvent、AXUIElement 或 AppleScript 脚本替代 XCUITest。真实全局热键由 XCUITest 发出具名活动，`Scripts/ui_keyboard.py` 在共享队列内通过本次 Tart 的虚拟键盘发送预设组合键。禁止调用 Runner 的 HID 投递接口、跳过热键用例、直接调用业务回调代替按键或以发送成功代替界面断言。

### 测试分层（任何功能或修复都必须补齐对应层）

| 层级 | 要求 | 位置 |
| --- | --- | --- |
| 单元测试 | 每个公开类型/方法至少一个用例，覆盖分支、边界、错误路径与默认值 | `QuickReplyCoreTests/`、`QuickReplyAppTests/` |
| 集成测试 | 两个以上组件真实接线（Store↔ViewModel、History↔ViewModel、Coordinator↔PasteService 等），外部依赖注入为临时对象 | `QuickReplyAppTests/` |
| 端到端测试（逻辑层） | 从用户操作入口到最终效果（如 选择短语→模板展开→写私有剪贴板→模拟 ⌘V 成功→使用次数+1→按设置复核目标和剪贴板后模拟回车。另测新建→编辑→保存→排序→收藏→复制→删除→重载校验落盘） | `EndToEndTests.swift` |
| UI 离屏渲染 | 每个窗口根视图（Peek / Manager / Settings）用临时数据构建、布局、绘制；新增窗口或大改视图必须补 | `ViewRenderingTests.swift` |
| 虚拟机 UI 端到端 | 驱动隔离的测试版 App 完成真实用户操作：状态栏/快捷键唤起浮层、搜索选择、核对私有剪贴板、隔离的原生文本框及填入反馈；管理页新建/编辑/保存/收藏/删除/真实拖拽排序；设置持久化与权限引导；每个用户可见交互入口至少一条路径 | `UITests/`（XCUITest） |
| 内存释放 | 持有 Timer / 监听 / observer / 状态栏项 / 窗口 / 跨对象闭包的对象，释放后 weak 引用必须为 `nil` | `MemoryTests.swift` |

### 强制规则

- **全功能自动化**。所有用户可见功能都必须覆盖单元、集成与用户操作路径。对系统权限分支注入已授权和拒绝两种结果，验证应用自己的引导及后续行为。权限相关业务逻辑不得因缺少真实系统授权而跳过。
- **XCUITest 必须真实运行**。新增或修改 UI、菜单、快捷键、窗口行为后，运行相关 XCUITest（如 `./Scripts/ui-test.sh testPeekFavoriteFilterShowsFavoritesOnly`）。改动共享 UI 或测试基础设施时运行 `./Scripts/test-all.sh`。工具缺失先安装，权限不足遵守下方零权限规则。逐项报告失败和跳过，禁止将跳过的用例算作通过。
- **禁止测试申请任何权限（最高优先级）**。所有 Swift Testing、XCUITest、测试版 App、Runner、脚本和 CI 均不得请求、诱导用户授予、重置或代为批准任何系统权限，包括输入法、输入监控、辅助功能、屏幕录制、自动化及剪贴板访问。遇到系统授权提示立即停止触发该提示的操作并修复测试路径，不操作弹窗，不要求用户授权。正式版由用户主动触发的权限流程保持不变。
- **禁止触发输入法授权**。XCUITest 只操作共享测试机的桌面，只使用点击、拖拽和系统控件完成常规操作。禁止使用 `typeKey`、`typeText` 等合成键盘输入，不切换或启用输入法，不允许让 `testmanagerd` 触发系统授权框。文本、按键路由和快捷键冲突规则用 Swift Testing 配合注入数据或离屏事件验证，界面层验证控件、焦点与反馈。四个真实热键用例只允许使用「虚拟机热键验收」所列的固定组合键，不发送普通按键或文本。
- **缺陷修复**：先写能复现缺陷的失败测试，再修复到通过；测试必须留在仓库中防回归。界面缺陷必须用 XCUITest 复现真实操作路径。
- **新增功能**：每个分支至少一个单元测试，外加一条集成或端到端用户路径；新增窗口视图必须补离屏渲染测试；每个用户可见交互入口（按钮、菜单、快捷键、拖拽、开关）必须补 XCUITest 路径。
- **禁止零测试入库**：新增公开类型/方法必须有测试引用。系统/框架胶水（`NSAlert`、`NSOpenPanel`、`SMAppService`、`KeyboardShortcuts` 全局注册等）可例外，但必须先把可测逻辑下沉到 ViewModel/Service 再测，并由 XCUITest 覆盖真实弹窗/快捷键路径。
- 新增或修改非平凡逻辑（分支、解析、存储、搜索、时序参数）必须带测试。
- **Swift Testing 层必须与生产完全隔离**：只使用临时目录、独立 UserDefaults suite、私有 NSPasteboard 和注入的临时 `phrases.json`；窗口呈现须注入离屏实现，菜单使用未安装的按钮，快捷键使用内存替身，按键事件只可直接调用处理函数，不得投递到系统队列。不得启动、退出或替换 `/Applications/CaCrQuickReply.app`，不得读写 `~/Library/Application Support/com.cacr92.quickreply` 下的真实数据。
- **XCUITest 层隔离规则**。仅在共享 macOS 测试机中运行 `UITests/project.yml` 生成的测试版（`com.cacr92.quickreply.uitest`）。`QUICKREPLY_SUPPORT_DIR` 指向专用目录下每次运行独立的临时目录。禁止操作正式实例和真实数据。测试 App 和 Runner 共用按运行目录命名的私有 `NSPasteboard`，测试结束后释放，不读取、清空、备份或还原系统剪贴板。使用独立 UserDefaults suite，跳过首次引导。
- **系统边界隔离**。测试模式不得调用真实 TCC 请求、打开隐私设置、启动全局输入监听或触发登录项注册。使用模拟权限结果，未配置时默认拒绝。填入只写私有剪贴板，测试版不向其他应用发按键。截图和长截图使用合成帧，不枚举真实窗口或查询外部辅助功能树。Swift Testing 的资源释放测试使用离屏窗口和本地监听替身。
- 需要 UI 目视验证时，Swift Testing 层用注入的临时数据离屏渲染（`NSHostingView`）；真实交互验证交给 XCUITest，不得为验证而启动或替换用户正在使用的生产实例。
- **视觉验收必须在最终回复中直接展示修改前后的图片**。修改前留存原图，修改后按同一界面、数据、窗口尺寸、主题和操作状态复拍，逐组标明「修改前」「修改后」并内嵌图片。不得只给文件路径、下载链接、文字描述或测试通过结论。缺少原图时，从修改前的代码快照在隔离环境补拍。逐项检查文案、换行、截断、对齐、间距、对比度和控件可达性，覆盖相关的浅色、深色和最小窗口，发现问题后修正并重新拍摄。使用真实渲染结果，注明离屏或虚拟机来源，遵守上述隔离与零权限要求。
- 新增持有 Timer / 监听 / observer / 状态栏项 / 窗口的对象时，必须在 `MemoryTests.swift` 补「释放即销毁」测试。
- 提交门槛：`./Scripts/check.sh` 全绿（严格格式检查 + 构建 + `swift test`）+ 本次改动相关的 XCUITest 用例全绿；改动共享 UI 或测试基础设施时跑全量 `./Scripts/test-all.sh`。普通推送和 PR 不触发 CI 或 Release。自动发版和手动 CI 共用 `./Scripts/check.sh --coverage` 及独立的 `asan`、`tsan`、`actors` 和 `performance` 检查，结果仅代表宿主机检查。
- 覆盖率下限：全量测试行覆盖率不得低于 65%（`./Scripts/check.sh --coverage` 强制）；新增或修改逻辑应补测试，而不是调低 `MIN_COVERAGE`。

### 功能 → 测试清单（新增功能时同步扩充）

| 功能 | 主要测试 |
| --- | --- |
| 短语模型、CRUD、持久化、导入导出、排序 | `PhraseTests`、`PhraseStoreTests` |
| 分组管理、批量操作、删除撤销、每日备份、损坏恢复 | `PhraseStoreTests`、`ManagerViewModelTests` |
| 模板变量（格式 / 默认值 / 记忆值）、拼音搜索、Excel 导入 | `TemplateEngineTests`、`FuzzySearchTests`、`ExcelImporterTests` |
| 剪贴板直接替换、历史与隐私过滤 | `PasteboardTransactionTests`、`ClipboardHistoryTests` |
| 管理界面（搜索/筛选/排序/收藏/复制/删除/保存/批量/富文本） | `ManagerViewModelTests`、`ViewRenderingTests`、`EndToEndTests` |
| 搜索浮层（筛选/筛选顺序拖拽与持久化/选择/快捷填入/悬停提示/剪贴板条目/新建） | `PeekViewModelTests`、`ViewRenderingTests`、`SettingsStoreTests`、`EndToEndTests`、`UITests` |
| 填入管线（模板/剪贴板版本/目标校验/⌘V/回车/次数/权限/富文本） | `PasteServiceTests`、`EndToEndTests` |
| 面板按键、窗口行为与浮层定位 | `PanelControllerTests` |
| 全局热键、单条短语快捷键与双击修饰键 | `HotKeysTests`、`DoubleTapDetectorTests`、`UITestIsolationTests`、`UITests`（虚拟键盘验证全局组合键及录制冲突） |
| 菜单、状态栏与常用短语子菜单 | `MenuAndStatusBarTests`、`ServicesMenuTests`（独立测试包） |
| 设置持久化（含浮层位置、剪贴板暂停） | `SettingsStoreTests` |
| 系统集成（Services / URL Scheme） | `AutomationTests` |
| 首次引导、资源释放 | `ViewRenderingTests`、`MemoryTests` |
| 虚拟机 UI：状态栏/浮层/搜索筛选/填入/管理/设置/剪贴板转短语 | `UITests/Tests/QuickReplyUITests.swift`（XCUITest） |
| 自动更新入口（主菜单/状态栏「检查更新…」、无 feed 时不启动） | `MenuAndStatusBarTests`、`AppUpdaterTests`、`UITests` |
| 共享测试机启动保护、用例过滤、验收包传输、结果完整性和异常收尾 | `UITestIsolationTests` |
| CI 与发布触发条件、版本比较和异常处理 | `ReleaseWorkflowTests` |
| 截图（选区几何/窗口推荐/窗口子区域/快捷标注栏/拖动/主题/捕获/长截图拼接/标注对象与渲染/复制/保存/热键/菜单） | `ScreenshotTests`、`CaptureGeometryTests`、`CaptureOverlayTests`、`ScrollCaptureTests`、`AnnotationDocumentTests`、`AnnotationRendererTests`、`AnnotationTypesTests`、`HotKeysTests`、`MenuAndStatusBarTests`、`MemoryTests`、`UITests`（菜单/浮层/快捷栏/主题设置） |

## 版本号规则（最高优先级）

- `Resources/Info.plist` 的 `CFBundleShortVersionString` 只能由用户明确要求时修改；当前软件版本保持 `1.0.1`。
- 禁止根据 `CHANGELOG.md` 的版本标题或条目、提交记录、发布说明、最新 release 自行提升、同步或回退软件版本号。
- 需要发版时，先得到用户明确指定的版本号，再修改 plist；`CHANGELOG.md` 只记录变更，不驱动版本号。

## 发布版代码混淆与调试符号

- SwiftPM 的 Release 只对 `QuickReply` 与 `QuickReplyCore` 使用独立 ABI 名称 `X4n` 和 `K7t`，关闭存储属性与枚举分支的反射名称。保留运行所需的类型信息、Objective-C 选择器、系统服务名、持久化键、签名身份和更新协议。Debug 与 XCUITest 使用原始名称。不要重写依赖、源文件或已签名二进制。
- `build.sh` 在签名之前通过 `Scripts/release-binary.sh` 验证架构、两个模块标识和 dSYM 的 UUID，剥离应用副本中的符号并复核。任一步失败均须阻止打包，禁止退回未处理的程序。按构建 UUID 保留 `build/Symbols/<UUID>/QuickReply.dSYM` 用于崩溃定位，不得放进 App、DMG、更新包或公开发布附件。
- 变更混淆配置时验证 Release 中的模块名、反射名称、旧 JSON 回读和菜单动作，检查实际签名、dSYM 匹配和更新包内容。混淆只能减少二进制中直接可读的信息。凭据与私钥始终留在客户端之外。

## 自动更新与 CI 发布

- 自动更新用 Sparkle（`Sources/QuickReply/App/AppUpdater.swift` 是唯一接触 Sparkle 的地方）；信息源是 `Resources/Info.plist` 的 `SUFeedURL`（`releases/latest/download/appcast.xml`）与 `SUPublicEDKey`。Bundle 没有 `SUFeedURL` 时更新器不启动。
- `CFBundleVersion` 由 `build.sh` 从 `CFBundleShortVersionString` 推导（1.2.3 → 1002003）；版本号修改必须遵守上面的「版本号规则」。
- `.github/workflows/release.yml` 仅在推送到 `main` 且改动 `Resources/Info.plist` 时自动启动。版本号必须比本次推送前更高，且高于最新 release tag（或尚无发布记录），才调用 `ci.yml` 测试，随后打包、签名并发布 DMG、zip 与 appcast.xml。版本查询失败时中止。
- 手动运行 CI 只做检查。手动运行 Release 可重试发布，仍需通过检查并满足高于最新 release 或首次发布的条件。
- 所需 secrets：`SPARKLE_PRIVATE_KEY`（EdDSA 私钥，`generate_keys -x` 导出）、`SIGNING_CERT_P12` + `SIGNING_CERT_PASSWORD`（`QuickReply Self-Signed` 身份）。私钥与证书绝不入库；缺失时 CI 明确失败或警告，不回退 ad-hoc 交付更新包。
- 更新包必须是 zip（`ditto`），保留 `Sparkle.framework` 符号链接与签名；`build.sh` 从内到外重签嵌套代码（XPC services → Updater.app → Autoupdate → framework → App），不要用 `--deep`。

## 常见易错点（代理必读，均真实发生过）

动相关代码前逐条对照。涉及测试时还要检查上方「隔离测试排错与防回归」。

- **截图超时与取消会并发完成**。超时分支先取得 `once.claim()`，再取消操作。取消可能唤醒等待中的任务并返回最后一帧，也可能抛出 `CancellationError`。两种路径都要验证只恢复一次且仍报告超时。用注入的超时回调和明确的同步信号复现，禁止依赖多等几秒或反复重跑碰运气。
- **TCC preflight 会滞后**：`CGPreflight…Access()` 可能在实际已授权时返回 false。必须以 `CGRequest…Access()` 的返回值为准（已授权时直接返回 true、不弹框）；忽略返回值会让用户每次都被要求重新授权（截图与填入都踩过）。`UITestMode` 下禁止发起真实 TCC 请求，测试断言引导路径。
- **用户可见文案不得硬编码 App 名**：UI 测试版是独立 App（`com.cacr92.quickreply.uitest`，名称「CaCrQuickReply UITest」），在 TCC 中是独立条目。权限引导与错误提示一律用 `AppInfo.displayName`，否则会引导用户勾错条目。
- **窗口子区域识别必须用 App 作用域的 AX 命中测试**：`AXUIElementCopyElementAtPosition` 要传目标窗口所属 App 的 AX 元素（`AXUIElementCreateApplication(ownerPID)`），传 system-wide 会命中最上层的全屏截图浮层自己。该能力依赖辅助功能权限，未授权时静默退化为整窗，**不得**在截图流程里发起 TCC 请求；无响应 App 需限制 AX messaging timeout，避免卡住悬停。
- **应用级主题用 `NSApp.appearance`**：一个赋值覆盖所有窗口/面板，这是系统机制；不要逐窗口传 `NSAppearance` 另造主题管线。用户说「主题」默认指整个应用（曾只做截图主题被纠正）。`NSColor.cgColor` 会把动态色固化，layer 背景必须在 `viewDidChangeEffectiveAppearance` 或 `draw` 时重新解析。
- **XCUITest 拖动浮层内自定义控件**：对无边框浮层里的自定义 AX 元素直接 `press(forDuration:thenDragTo:)` 会被当成 ScrollView 而失败（`Failed to swipe ... Descendants matching type ScrollView -> Group`）；macOS 27 上它甚至一个事件都不投递。用 `coordinate(withNormalizedOffset:)` 算好起点，改用 `click(forDuration:thenDragTo:)`（仓库里拖拽排序的写法）。
- **SourceKit/LSP 诊断有索引延迟**：刚改完代码常报「no member / cannot convert」等假错误；以 `swift build`、`swift test` 的结果为准，不要为假诊断回退正确改动。
- **难复现缺陷先建 feedback loop**：按 `diagnosing-bugs` 技能执行；改 UI/主题后按 `apple-design`、`swiftui-specialist` 的检查清单自查。

## 提交与协作规则

- 分支 `main`，远端 `origin` = https://github.com/cacr92/CaCrQuickReply，保持本地与远端一致。
- **每次提交前必须先同步本地和远端 `main`，严格按以下顺序执行。** 此要求同样适用于隔离工作树、临时分支以及同一任务中的每次独立提交。
    1. 执行 `git fetch origin main`，核对本地 `main`、`origin/main` 和实际远端 `main` 的提交。若本地落后，在确认本地 `main` 工作树干净后，进入该工作树执行 `git merge --ff-only origin/main`。确认本地与远端 `main` 指向同一提交后再继续。
    2. 将最新 `main` 同步到当前任务工作树，确认包含最新主线并完成所需验证。提交前再次核对远端，若主线有更新，从第 1 步重新执行并复测受影响部分。
    3. 仅暂存本次任务涉及的文件，再提交。按用户授权合入并推送 `main`，推送后再次核对本地与远端 `main` 一致。

    如遇本地超前、分叉、冲突或其他任务的改动阻碍同步，先保留现场并处理同步问题。禁止跳过同步直接提交、强制推送、重置或覆盖他人改动。
- 提交信息用中文、Conventional Commits 前缀：`feat:` `fix:` `refactor:` `test:` `docs:` `chore:`。
- 不提交 `.build/`、`build/`、`dist/`、`.DS_Store`、任何密钥或本地配置。
- 不要在未运行测试的情况下声称改动完成；权限、热键、焦点行为须由代理验证，区分离屏逻辑、虚拟机真实交互和受系统权限限制而未覆盖的部分，不把跳过算作通过。
