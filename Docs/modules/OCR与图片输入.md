# OCR 与图片输入

## 从哪里改

[AppDelegate+MenusAndHotKeys](../../Sources/Seven/AppDelegate+MenusAndHotKeys.swift) 装配菜单行、目标动作与快捷键；[AppStatusMenu](../../Sources/Seven/AppStatusMenu.swift) 生成原生分组。[AppDelegate+ImageActions](../../Sources/Seven/AppDelegate+ImageActions.swift) 区分编辑与识别，[ImageImport](../../Sources/Seven/ImageImport.swift) 读取图片。[OCRCoordinator](../../Sources/Seven/OCRCoordinator.swift) 管理识别任务，[ScreenshotOCRWindowController](../../Sources/Seven/ScreenshotOCRWindowController.swift) 管理结果会话和原图。

## 必须保住什么

- 菜单栏按“翻译／截图／OCR”平铺。翻译依次为划词翻译、截图翻译、输入翻译、翻译并替换、历史记录；截图为截图、长截图、打开本地图片…、从剪贴板钉图；OCR 为 OCR、剪贴板 OCR、打开 OCR 窗口。设置与退出在末尾。动作与当前注册的快捷键对应。钉图输入类型见[截图与钉图](截图与钉图.md)。
- “打开本地图片…”进入编辑，Finder 打开图片进入 OCR；文件关联使用 Viewer/Alternate。只读本地原文件，一次处理一张。编辑和剪贴板 OCR 的图片入口只接受图像。打开图片不自动翻译或保存。
- 独立 OCR 在本机识别；静默 OCR 成功时只复制结果。新请求或取消使旧请求失效。新的普通结果替换旧会话并继承钉住状态；替换时释放旧原图并取消旧会话的任务。
- 未钉住时点窗外会临时隐藏 OCR 窗口。开始截屏或框选 OCR 前也会临时隐藏窗口，以免把它一起截入。隐藏保留原图、识别或编辑后的正文、撤销历史和钉住状态，从菜单重开会复用该会话。符合条件的大位图在隐藏 2 秒后进行无损压缩，使用原图时再解压。
- 点击左上角红叉或按 ⌘W 会结束 OCR 会话。关闭时保存窗口位置和尺寸，取消识别、原图分析和压缩，释放图像、正文、撤销历史和窗口。再次选择“打开 OCR 窗口”会创建空白、未钉住的窗口，恢复窗口位置和尺寸；载入图片后仍按之前的偏好显示原图。退出应用时也释放会话。
- 系统默认深色下，OCR 结果窗口使用解析后的主题底色，避免顶栏、内容区和窗口留白受桌面壁纸染色。
- 本机正文 OCR 会将小尺寸标准 RGB 位图等比放大后提交给 Vision。长图与高密度截图按重叠纵向切片依次识别，行框回映到原图，重复候选只在相邻接缝处去除。中尺寸图片有规则小字带且首轮漏检明显时，才放大切片重试，覆盖明显提升才采用重试结果。原图选字独立分析。
- 智能排版按明确分栏和物理行恢复阅读顺序，再合并正文软折行。确认是同栏内密集表格时，按行重组字段并保留识别字符。检测到的代码、终端、连续记录行和邻接标签保留物理换行；高置信的单栏代码有稳定缩进间距时恢复缺失的前导空格。同栏且有充分行距证据的段落分界恢复一个空行。
- OCR 编辑区保留原样标点和手工修正。空白或识别中的正文不能排版。OCR 窗口内按住 ⌘ 滚动滚轮或触控板可调整并记住正文字号。未编辑时切换排版从同一份识别结果重新生成；编辑后按当前文本排版。撤销或重做排版及重新识别时，连同正文恢复对应的排版模式和识别来源。
- 「设置 → OCR 服务」沿用翻译服务的列表、详情和草稿流程，服务与凭据独立保存。未修改的新建草稿离开时直接丢弃，完整的复制草稿可主动保存。预设填写视觉模型，也可配置自定义兼容端点或从非内置翻译服务复制。验证发送内置「OK」测试图，请求结果必须识别出 OK。官方明确不支持图片输入的 DeepSeek Pro 会直接提示改用 deepseek-flash。兼容的本机端点可留空 API Key。AI 详情复用翻译服务的连接字段、模型选择器和超时，默认超时 60 秒。本机 OCR 固定在第一项，识别语言在其详情中调整。AI 服务可同时启用并拖动排序，菜单沿用列表顺序。
- 结果窗右栏底部在排版按钮旁显示当前结果来源。展开或收起原图时保持同一位置。原生菜单平铺本机和所有已启用、配置有效的 AI 服务，主机显示在提示里。只有本机可用时，菜单提供前往 OCR 服务设置的入口。「重新识别」重跑当前来源。本机识别语言在「设置 → OCR 服务 → 本机 OCR」选择。
- 同一图片会话按本机语言、AI 服务实例各缓存识别结果。选中有缓存的来源立即显示，选中无缓存的 AI 服务或重跑 AI 才明确发送当前图片。发送前核对端点、协议和模型，改动这些字段使对应缓存失效。换图或关闭清空缓存，缓存不落盘。静默 OCR 和初次识别始终使用本机 Vision。
- 原图栏底部以次要文字色显示识别进度，失败时用主题错误色。识别中显示取消按钮，收起原图时移到窗口底栏。识别期间保留已有正文，允许选中、滚动和复制，完成、失败或取消后恢复编辑。显示 AI 正文时改本机语言，仅刷新本机缓存。失败或取消保留正文。切换缓存结果可整块撤销或重做，并恢复正文、排版及来源。智能排版与保留换行模式逐字显示 AI 结果。
- 框选 OCR 默认使用 ⌃⌥O。可清空、恢复默认或重新录制，清空状态跨重启保留。其余 OCR 入口默认不分配快捷键。
- [OCRImagePreview](../../Sources/Seven/OCRImagePreview.swift) 支持滚轮缩放、拖动平移、原图文字选择。右键或单击图片周围空白恢复适应并居中；拖动、图片内单击和选择文字都不能触发空白单击复原。正文编辑与原图选择分别维护。

## 怎样验证

[图片导入](../../Tests/SevenTests/ImageImportTests.swift) 覆盖剪贴板、本地格式、快捷键及空白单击；[OCR 协调器](../../Tests/SevenTests/OCRCoordinatorTests.swift) 覆盖取消与静默结果。[选区用途](../../Tests/SevenTests/OCRCapturePurposeTests.swift)、[原图文字选择](../../Tests/SevenTests/OCRImageSelectionTests.swift) 与[排版](../../Tests/SevenTests/OCRResultLayoutTests.swift) 分别验证框选、原图操作和正文。

[OCR 窗口](../../Tests/SevenTests/ScreenshotOCRTests.swift) 覆盖隐藏后的原图压缩和还原、主动关闭时取消任务，以及从菜单重新打开空白会话。

[本机 OCR 切片](../../Tests/SevenTests/OCRVerticalTilingTests.swift) 覆盖长图和高密图分流、小字重试采纳、原图坐标、接缝去重及取消。

[AI OCR 协议测试](../../Tests/SevenTests/AIImageTextRecognizerTests.swift) 使用离线响应验证四种图像协议、图片编码、错误与取消。[AI OCR 窗口测试](../../Tests/SevenTests/OCRAIWindowTests.swift) 注入服务验证显式触发、逐服务缓存切换、切语言、加载期只读、过期配置、关闭与撤销。独立服务库测试覆盖凭据与翻译服务的隔离、复制、Gemini 路径和过期菜单。测试连接使用本地模拟响应检查程序化图片及纯文本模型的错误反馈。

实测时，设置 `SEVEN_LIVE_AI_OCR_TESTS=1`，用同前缀的 `_ENDPOINT`、`_MODEL`、`_STYLE`、`_KEY` 配置服务，并用 `_IMAGE`、`_OUTPUT` 指定输入和输出文件。运行 `swift test --filter testOptInLiveTranscription`。仅使用允许发给该服务的图片，输出文件放在仓库外。
