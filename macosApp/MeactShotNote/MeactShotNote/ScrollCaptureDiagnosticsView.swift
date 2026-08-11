import SwiftUI
import AppKit
import StitcherKit

/// 设置页中的诊断浏览器：只管理最近记录，标记为回归用例的副本由 store 放入独立 cases 目录。
struct ScrollCaptureDiagnosticsView: View {
    @State private var records: [ScrollCaptureDiagnosticRecord] = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("长截屏诊断")
                    .font(.headline)
                Spacer()
                Button("清空最近记录") {
                    clearRecent()
                }
                .disabled(records.isEmpty)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if records.isEmpty {
                Text("最近没有长截屏记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(records) { record in
                    HStack(spacing: 10) {
                        thumbnail(for: record)
                            .frame(width: 72, height: 54)
                            .background(Color.secondary.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.directoryName)
                                .font(.subheadline)
                            Text("\(record.frameCount) 帧 · \(String(format: "%.0fx", record.scale)) · \(cacheSizeText(for: record))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Button("Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([record.directory])
                        }

                        Button("标记问题") {
                            markCase(record)
                        }

                        Button("删除") {
                            delete(record)
                        }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .scrollCaptureDiagnosticsChanged)) { _ in
            reload()
        }
    }

    /// 从记录结果图生成固定尺寸缩略图，缺失文件时显示占位符而不隐藏记录。
    private func thumbnail(for record: ScrollCaptureDiagnosticRecord) -> some View {
        let url = record.directory.appendingPathComponent(record.resultFilename)
        return Group {
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
    }

    /// 重新读取 recent 列表，并把文件系统错误转换为设置页可见提示。
    private func reload() {
        do {
            records = try ScrollCaptureDiagnosticsStore.listRecent()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 请求标签后复制当前记录到 cases，成功后保留原 recent 记录。
    private func markCase(_ record: ScrollCaptureDiagnosticRecord) {
        let alert = NSAlert()
        alert.messageText = "标记为问题 case"
        alert.informativeText = "请输入 case 目录名"
        let field = NSTextField(string: "\(record.directoryName)-scroll-issue")
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            _ = try ScrollCaptureDiagnosticsStore.markCase(record, caseName: field.stringValue)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 删除单条 recent 目录并立即刷新列表。
    private func delete(_ record: ScrollCaptureDiagnosticRecord) {
        do {
            try ScrollCaptureDiagnosticsStore.deleteRecent(record)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 清空 recent 记录并广播变化，cases 中的标记用例不受影响。
    private func clearRecent() {
        do {
            try ScrollCaptureDiagnosticsStore.clearRecent()
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 递归汇总记录目录文件大小，并使用系统字节格式供用户判断清理价值。
    private func cacheSizeText(for record: ScrollCaptureDiagnosticRecord) -> String {
        guard let enumerator = FileManager.default.enumerator(
            at: record.directory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            return "0 MB"
        }
        let bytes = enumerator.compactMap { item -> Int64? in
            guard let url = item as? URL,
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey]) else { return nil }
            return Int64(values.fileSize ?? 0)
        }.reduce(0, +)
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

extension Notification.Name {
    static let scrollCaptureDiagnosticsChanged = Notification.Name("scrollCaptureDiagnosticsChanged")
}
