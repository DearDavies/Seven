# Seven 代码结构

## 启动与装配

[App.swift](../Sources/Seven/App.swift) 是装配根。带启动参数的共享面板进程和识别进程在此直接分流。正式主包在读取首次使用状态前，将旧偏好域复制到空的新域。随后创建 AppDelegate，装配菜单与快捷键。翻译模型、翻译浮窗、设置与历史窗口控制器均按需延迟创建；设置与历史窗口在关闭后卸载 SwiftUI 视图树并保留窗口复用，暂存架栏收起后释放面板。首次引导与图片、外部命令冷启动的优先级见[设置与服务草稿](modules/设置与服务草稿.md)。

[ExternalCommand](../Sources/Seven/ExternalCommand.swift) 定义外部动作并独立解析包内注册的 URL scheme。[AppDelegate+ExternalCommands](../Sources/Seven/AppDelegate+ExternalCommands.swift) 在主 actor 将已验证的命令交给现有交互入口。无效 URL 静默忽略，动作和参数的公开约定见 [README](../README.zh-CN.md)。

`Info.plist` 通过 `LSEnvironment` 设置 `MallocSpaceEfficient=1`，使分配器在释放内存时更积极地把空闲页标为可回收，并停用大块内存缓存。这些页不再计入应用占用，由系统决定何时收回。识别进程和共享面板进程会继承该设置。它只在经 LaunchServices 打开应用时生效，直接运行可执行文件时须自行设置同名环境变量。该设置没有公开文档，升级系统或 SDK 后须重新实测闲置内存。

启动时后台遍历一次临时目录，仅对符合 Seven 暂存命名规则的条目读取目录属性。截图共享、拖放、录屏交付和录屏工作区沿用各自的过期条件，跳过符号链接和仍在使用的工作区。

## 共享数据与系统边界

- [AppUpdater](../Sources/Seven/AppUpdater.swift) 管理更新资格、按芯片架构路由更新源（旧通用源 `appcast.xml` 按本机芯片重定向至 `appcast-arm64.xml` 或 `appcast-x86_64.xml`，含 Rosetta 2 识别）、「自动下载并安装」偏好（含旧版设置迁移）及可用版本状态，使用协议隔离 Sparkle。设置窗与状态菜单读取同一状态。
- [AppDataPaths](../Sources/Seven/AppDataPaths.swift) 管理 Application Support 下的 Seven 数据目录。ECDICT 词库沿用共享目录。开发变体的诊断日志、凭据、翻译历史、收藏夹和暂存架使用 `Seven-<name>` 目录。用户偏好存于当前应用域。
- [FileCredentialStore](../Sources/Seven/FileCredentialStore.swift) 按服务实例 ID 在本地 credentials.json 分槽，通过文件锁与原子替换协调跨进程更新。
- [HistoryStore](../Sources/Seven/HistoryStore.swift) 分别按需加载历史和收藏夹，由 [HistoryArchive](../Sources/Seven/HistoryArchive.swift) 独立管理原子写入、损坏归档与恢复。关闭历史窗口后保留视图选择和搜索条件，释放已落盘的超预算快照，保留写入失败的快照供下次写入重试。
- [ScreenshotShelfStore](../Sources/Seven/ScreenshotShelfStore.swift) 独立管理暂存架条目（每条一个文件，元数据在扩展属性中，缩略图放缓存目录）并准备 PNG 与缩略图（普通截图在后台任务中准备，长截图在主 actor 上分段编码并定期让出），主 actor 负责按序发布、清空和淘汰。截图动作出口只交付符合归档范围的成品。
- [InterfaceLocalization](../Sources/Seven/InterfaceLocalization.swift) 负责界面语言选择和资源解析。工程流程、本地化和诊断数据边界见[根规则](../AGENTS.md)。

## 线程与任务所有权

[AppDelegate](../Sources/Seven/App.swift) 在主 actor 管理 AppKit 窗口、截取入口和会话所有权；[TranslationModel](../Sources/Seven/TranslationModel.swift) 在主 actor 管理翻译状态、代次及服务任务。两组扩展按职责拆文件，写状态仍通过所属类型的操作入口。

[OCRWorkerClient](../Sources/Seven/OCRWorkerClient.swift) 是使用识别模型的唯一入口，管理识别进程的启动、复用、取消和退出。识别进程由 `App.swift` 按启动参数在读取偏好和创建 `NSApplication` 之前进入 [OCRWorkerHost](../Sources/Seven/OCRWorkerHost.swift)，两端通过一对 socket 通信。

网络请求、系统捕获和识别可能在取消后返回。把结果交给 UI 前核对所属会话或代次。系统窗口与视图操作留在主 actor；系统服务、凭据和网络边界优先复用现有协议，以便测试替换依赖。
