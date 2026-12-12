#if DEBUG || SEVEN_DEVELOPMENT
import SwiftUI
import AppKit

extension SettingsView {
    var diagnosticsPane: some View {
        SettingsForm {
            let selection = SelectionReadSummary(log: diagnosticText)
            SettingsGroup("划词读取") {
                SettingsValueRow(title: "直接读取", value: "\(selection.accessibility) 次")
                SettingsValueRow(title: "复制取词", value: "\(selection.copy) 次")
                SettingsValueRow(title: "复制超时", value: "\(selection.copyTimedOut) 次")
                SettingsValueRow(title: "未获取到选区", value: "\(selection.noSelection) 次")
            } footer: { SettingsNote(text: "复制取词为 0 而复制超时不为 0 时，复制取词可能已失效。") }

            SettingsGroup("滚动截图诊断") {
                SettingsToggleRow("记录滚动截图诊断", isOn: $scrollDiagnosticsEnabled,
                    explanation: "仅记录滚动方向、尺寸、匹配结果与耗时，不保存截图或页面文字。")
                SettingsButtonRow("诊断文件") {
                    Button("打开滚动截图诊断文件夹") {
                        try? FileManager.default.createDirectory(at: ScreenshotScrollTrace.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                        NSWorkspace.shared.open(ScreenshotScrollTrace.directory)
                    }
                }
            }

            SettingsGroup("本地日志") {
                SettingsButtonRow("日志文件") {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([diagnostics.fileURL]) }
                }
                SettingsButtonRow("清空日志") {
                    Button("清空日志", role: .destructive) { confirmingLogClear=true }
                }
            } footer: { SettingsNote(text: "仅保存在本机 · 日志不含原文、译文或密钥") }
            SettingsGroup("记录") { SettingsLogRow(text: diagnosticText) }
            SettingsFooter("刷新", action: { Task { await refreshDiagnostics() } }) {
                EmptyView()
            }
        }
    }
    @MainActor func refreshDiagnostics() async { diagnosticText = await diagnostics.contents() }
}

/// Counts selection reads in the diagnostic log so a copy fallback that fails everywhere is visible during trials.
struct SelectionReadSummary: Equatable {
    var accessibility = 0
    var copy = 0
    var copyTimedOut = 0
    var noSelection = 0

    init(log: String) {
        for line in log.split(whereSeparator: \.isNewline) {
            let tokens = line.split(separator: " ")
            guard tokens.count > 2 else { continue }
            let fields = Dictionary(tokens.dropFirst(3).compactMap { token -> (Substring, Substring)? in
                guard let separator = token.firstIndex(of: "=") else { return nil }
                return (token[..<separator], token[token.index(after: separator)...])
            }, uniquingKeysWith: { first, _ in first })
            switch (tokens[2], fields["route"], fields["reason"]) {
            case ("selection_read_succeeded", "accessibility"?, _): accessibility += 1
            case ("selection_read_succeeded", "copy"?, _): copy += 1
            case ("selection_read_failed", _, "copyTimedOut"?): copyTimedOut += 1
            case ("selection_read_failed", _, "noSelection"?): noSelection += 1
            default: continue
            }
        }
    }
}

private struct SettingsLogRow: View {
    let text: String
    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(text.isEmpty ? "暂无诊断记录" : text).font(Design.Text.code.font).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }.frame(minHeight: Design.Settings.logMinimumHeight)
    }
}
#endif
