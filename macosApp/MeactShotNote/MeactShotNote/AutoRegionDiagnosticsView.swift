import SwiftUI
import AppKit
import StitcherKit

/// 设置页中的自动拾取诊断入口：打开 recent 列表 HTML，或在 Finder 中显示目录。
struct AutoRegionDiagnosticsView: View {
    @State private var sessionCount = 0
    @State private var indexExists = false
    @State private var diagnosticsEnabled = false
    @State private var errorMessage: String?

    private var baseDirectory: URL {
        AutoRegionDiagnosticsSession.defaultBaseDirectory
    }

    private var indexURL: URL {
        baseDirectory.appendingPathComponent("index.html")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自动拾取诊断")
                    .font(.headline)
                Spacer()
                Button("打开列表 HTML") {
                    openIndexHTML()
                }
                .disabled(!diagnosticsEnabled && sessionCount == 0 && !indexExists)

                Button("Finder") {
                    revealInFinder()
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            Text(statusText)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .onAppear(perform: reload)
    }

    private var statusText: String {
        if !diagnosticsEnabled {
            return "当前构建未开启自动拾取诊断（需 `--auto-region-logs on`）。已有记录仍可打开。"
        }
        if sessionCount == 0 && !indexExists {
            return "最近没有自动拾取诊断记录。完成或取消一次自动拾取后会生成 HTML。"
        }
        return "最近 \(sessionCount) 次 · 打开列表页可进入每次的 report.html"
    }

    private func reload() {
        diagnosticsEnabled = AutoRegionDiagnosticsSession.isEnabledInBundle()
        let items = AutoRegionDiagnosticsSession.listRecentSummaries()
        sessionCount = items.count
        indexExists = FileManager.default.fileExists(atPath: indexURL.path)
        errorMessage = nil
    }

    private func openIndexHTML() {
        do {
            if !FileManager.default.fileExists(atPath: indexURL.path) {
                try AutoRegionDiagnosticsSession.regenerateIndexHTML()
            }
            guard FileManager.default.fileExists(atPath: indexURL.path) else {
                errorMessage = "还没有可打开的列表页，请先完成一次自动拾取"
                reload()
                return
            }
            NSWorkspace.shared.open(indexURL)
            errorMessage = nil
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func revealInFinder() {
        let recent = baseDirectory.appendingPathComponent("recent", isDirectory: true)
        let target: URL
        if FileManager.default.fileExists(atPath: indexURL.path) {
            target = indexURL
        } else if FileManager.default.fileExists(atPath: recent.path) {
            target = recent
        } else {
            target = baseDirectory
        }
        try? FileManager.default.createDirectory(
            at: target.hasDirectoryPath ? target : target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.activateFileViewerSelecting([target])
        reload()
    }
}
