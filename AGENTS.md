# Seven 工程规范

## 项目概况

Seven 是原生 macOS 效率套件，融合 AI 翻译、屏幕截图与本机 OCR，采用 Swift Package，支持 macOS 14 及以上版本。Sparkle 2 是应用更新依赖，SwiftPM 使用仓库锁定的版本。功能说明与配置方式见多语言 README（[English](README.md)、[简体中文](README.zh-CN.md)、[繁體中文](README.zh-TW.md)、[日本語](README.ja.md)、[한국어](README.ko.md)、[Español](README.es.md)）；修改用户可见功能、安装方式或链接时需同步全部 6 份 README。

## 开发任务与必读文档

| 开发任务 | 必读文档 |
|---|---|
| 查启动顺序、共享数据与并发所有权 | [代码结构](Docs/Seven代码结构.md) |
| 改界面组件、主题、反馈或无障碍 | [设计规范](Docs/Seven设计规范.md)，再读对应模块页 |
| 改翻译浮窗、服务请求、划词或输入框写回 | [翻译与原地替换](Docs/modules/翻译与原地替换.md) |
| 改首次引导、设置导航、服务编辑或验证 | [设置与服务草稿](Docs/modules/设置与服务草稿.md) |
| 改冻结选区、标注、钉图、保存或系统共享 | [截图与钉图](Docs/modules/截图与钉图.md) |
| 改滚动采集、拼接或长图编辑 | [长截图](Docs/modules/长截图.md) |
| 改 OCR、图片导入、菜单栏项目或图片快捷键 | [OCR 与图片输入](Docs/modules/OCR与图片输入.md) |
| 签名、公证、制作 DMG 或发布更新 | [发版与公证](Docs/Release.md) |

## 常用命令

```sh
swift build              # 必须零警告
swift test               # 必须全部通过
./build-app.sh release   # 打包当前架构，优先使用 Developer ID Application 签名
./Tools/release.sh       # Universal 发布包、公证与 Sparkle appcast
```

## 硬性规则

1. **测试默认离线，使用 mock 或显式临时目录。** 禁止读写真实凭据文件或访问真实钥匙串。联网检查由环境变量显式启用，默认使用 `XCTSkip` 跳过。可参考 `SEVEN_LIVE_TRANSLATION_TESTS`。
2. 每次提交前运行 `swift build` 和 `swift test`。构建须零警告，测试须全部通过。
3. 禁止新增 `try!` 和 `as!`。强解包仅用于有明确不变量的地方。
4. 诊断日志用于记录关键操作，排查偶发、难以复现的故障。
   - 允许记录关键操作事件、状态流转、错误类型及脱敏技术指标，包括耗时、字符数或数量、屏幕或图像像素尺寸、语言代码、服务主机等。
   - 严禁记录用户原文、译文、剪贴板或 OCR 文本、截图图像、窗口标题、API Key 或其他凭据，以及含本机用户名的文件路径。
   - 诊断页仅在 Debug 与带 `--variant` 的开发包显示（`DEBUG || SEVEN_DEVELOPMENT`），正式 Release 隐藏。
   - `ScreenshotScrollTrace` 仅在开发包中经手动开启后运行，只向 `/tmp/seven-scroll-diagnostics` 写入几何、时序与固定分类，独立于常规导出。
5. 禁止新增硬编码密钥。第三方网页公开下发的非凭据参数常量可放在对应服务实现中，新增时记录来源和核对日期。
6. 打包脚本需要可用的 Developer ID Application 证书或本机开发签名钥匙串。沙箱环境只运行 `swift build` 和 `swift test`。有本机签名环境时，打包前先退出正在运行的 Seven。
7. 新增用户可见文案使用简体中文，与现有界面用语保持一致。新增或修改本地化键时同步全部受支持界面语言（当前为简中、繁中、英、日、韩、西），保持格式占位符一致。复数与系统文案分别更新对应的 `Localizable.stringsdict` 与 `InfoPlist.strings`。
8. 仓库文件、测试样本和提交内容使用可公开分享的路径和示例，禁止包含私人资料或真实凭据。
9. 行为变更时，原地更新该行为的主定义，删除或改写失效的旧描述。历史经过留在提交记录。
10. **自动化测试验证可观察的行为契约**，不写纯样式与一次性验收快照。
    - 覆盖核心逻辑、协议解析、状态转换与取消、持久化与迁移及隐私安全边界；导出像素与透明度、命中与焦点、本地化资源与格式占位符等影响功能或数据正确性的约定按契约验证。
    - 优先通过生产逻辑验证结果；必须经过 AppKit 或系统边界时使用最小夹具，断言操作结果、事件路由、焦点或资源生命周期。
    - 视觉样式、文案润色和交互手感通过试用验收，不写控件结构、菜单顺序、默认值和一次性验收快照。

## 文件所有权

同一时刻由一名贡献者修改同一文件族。开始前先与其他贡献者确认范围。

- `App.swift` 与 `AppDelegate+*.swift` 共同持有应用任务和状态。修改受保护属性时核对 `AppDelegateStateLintTests`。
- `TranslationModel.swift` 与 `TranslationModel+*.swift` 属于同一个 `@MainActor` 类型，共用状态和任务所有权。修改受保护属性时核对 `TranslationModelStateLintTests`。
- `DesignSystem.swift` 与 `SettingsComponents.swift` 共同组成设计组件层。

并行修改其他文件时也应提前明确各自的范围。

## 开发与审查

- 在独立分支开发，`main` 通过合并更新。代码注释与提交信息使用英文，提交首行概括改动。
- 实现后运行构建和测试。涉及界面、声音或交互的改动，先交付试用并处理反馈，再审查最终差异。
- 自审检查 `git diff main...<分支>`。每个发现注明文件、行号、触发场景、实际结果、严重度和修法。列明已检查且未发现问题的路径，以及仍缺少证据的待确认项。
- 涉及并发、网络签名、隐私与日志、凭据或数据持久化语义的改动，必须由未参与实现的人独立审查。仅在这些范围之外，文档、注释及带回归测试的少量行修复可免独立审查。
- 修复行为缺陷先复现并确认回归测试在旧代码上失败，纯视觉调整记录人工验收结果。验证报告附命令和输出摘要，注明回归测试对旧行为的检测结果。

## 已知注意事项

- 合并前运行 `git branch --show-current`，确认目标工作树位于预期分支。
- 不同工作树构建的正式包使用同一 Bundle ID。独立试用可用 `./build-app.sh release --variant <name>`，生成带独立 Bundle ID 及凭据、翻译历史和收藏数据目录的 `Seven-<name>.app`。
- 使用当前的 AppKit 翻译浮窗和截图协调器。禁止恢复已删除的 SwiftUI 浮窗 `TranslationView`、旧 `ScreenshotCaptureCoordinator` 或内置智谱密钥。
