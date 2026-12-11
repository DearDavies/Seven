# Seven 工程规范

Seven 是原生 macOS 效率套件（AI 翻译、截图、本机 OCR），以 Swift Package 构建。用户文档为 [README](README.md) 及译本（[简中](README.zh-CN.md)、[繁中](README.zh-TW.md)、[日](README.ja.md)、[韩](README.ko.md)、[西](README.es.md)）：修改用户可见功能、安装方式或链接时同步全部 6 份，结构与链接一致由测试检查，内容需人工核对。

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
swift build              # CI 以 -warnings-as-errors 构建，须零警告
swift test               # 每次提交前运行，须全部通过
./build-app.sh release   # 打包当前架构；--variant <name> 生成独立 Bundle ID 与数据目录的试用包
./Tools/release.sh       # Universal 发布包、公证与 Sparkle appcast
```

## 由测试执行的规则

以下规则以测试为准，违反即失败，不在此重复细节：`RepositoryPolicyLintTests`（`try!`/`as!`、已删除旧类型、英文注释、凭据与本机路径、离线测试、诊断字段白名单、README 结构）、`AppDelegateStateLintTests` 与 `TranslationModelStateLintTests`（受保护状态的写入文件）、`InterfaceLocalizationTests`（六种界面语言的键、复数、InfoPlist 与占位符）、`DevelopmentDiagnosticsTests` 与 `ScreenshotScrollTraceTests`（诊断仅限开发渠道）、`DocumentationIntegrityTests`（文档链接与上表路由）、`DesignTokenLintTests`（颜色、字号与动画时长只取自设计令牌或带理由的例外）。

## 需要判断的规则

1. 强解包只用于有明确不变量的地方。
2. 诊断日志的值只放脱敏技术指标；在白名单加字段前确认它不会带出用户文本、窗口标题、图像、凭据或含用户名的路径。
3. 第三方网页公开下发的非凭据参数可写在对应服务实现中，注明来源与核对日期。
4. 新增用户可见文案用简体中文并沿用现有界面用语，同时补齐其余五种语言。
5. 行为变更时原地改该行为的主定义，删除失效描述；历史留在提交记录。
6. 自动化测试验证可观察的行为契约：核心逻辑、协议解析、状态转换与取消、持久化与迁移、隐私边界，以及导出像素、命中与焦点等影响正确性的约定。优先经生产逻辑断言结果，必经 AppKit 时用最小夹具。不为视觉样式、控件结构、菜单顺序、默认值写测试或一次性快照，这些靠试用验收。
7. 打包需要 Developer ID Application 证书或本机开发签名钥匙串；沙箱只运行 `swift build` 和 `swift test`；打包前退出正在运行的 Seven。
8. 禁止私自新增用户未明确要求的功能、按钮、入口或设置项；如发现需求提到仓库内原本不存在的功能，须先核实并向用户确认，不得擅自补造。

## 协作与审查

- 同一文件族同一时刻只由一人修改，开始前确认范围：`App.swift` 与 `AppDelegate+*.swift`；`TranslationModel*.swift`；`DesignSystem.swift` 与 `SettingsComponents.swift`。
- 在独立分支开发，`main` 只经合并更新，合并前运行 `git branch --show-current`。提交信息用英文，首行概括改动。
- 界面、声音或交互改动先交付试用并处理反馈，再审查最终差异。自审 `git diff main...<分支>`，每个发现注明文件行号、触发场景、实际结果、严重度与修法，并列出已查无问题的路径和待确认项。
- 涉及并发、网络签名、隐私与日志、凭据或持久化语义的改动，须由未参与实现的人独立审查。
- 修缺陷先复现，确认回归测试在旧代码上失败；验证报告附命令与输出摘要。
