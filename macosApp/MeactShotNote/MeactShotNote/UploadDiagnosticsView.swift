import AppKit
import StitcherKit
import SwiftUI

/// 在设置页展示最近上传结果，并提供原始 JSON 日志定位与清理入口。
struct UploadDiagnosticsView: View {
    @State private var records: [UploadDiagnosticRecord] = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("上传记录")
                    .font(.headline)
                Spacer()
                Button("Finder") {
                    revealLogFile()
                }
                .disabled(!logFileExists)

                Button("清空") {
                    clear()
                }
                .disabled(records.isEmpty)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if records.isEmpty {
                Text("最近没有上传记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(records.prefix(10)) { record in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: statusSymbol(for: record.status))
                            .foregroundColor(statusColor(for: record.status))
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(captureTypeText(record.type)) · \(statusText(for: record))")
                                .font(.subheadline)
                            Text(detailText(for: record))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Text(record.startedAt.formatted(date: .abbreviated, time: .standard))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .uploadDiagnosticsChanged)) { _ in
            reload()
        }
    }

    private var logFileExists: Bool {
        FileManager.default.fileExists(atPath: UploadDiagnosticsStore.logFileURL().path)
    }

    private func reload() {
        do {
            records = try UploadDiagnosticsStore.list()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func clear() {
        do {
            try UploadDiagnosticsStore.clear()
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func revealLogFile() {
        NSWorkspace.shared.activateFileViewerSelecting([UploadDiagnosticsStore.logFileURL()])
    }

    private func captureTypeText(_ type: String) -> String {
        switch type {
        case "area": "区域截图"
        case "scroll": "长截屏"
        default: type
        }
    }

    private func statusText(for record: UploadDiagnosticRecord) -> String {
        switch record.status {
        case .uploading:
            return "上传中"
        case .succeeded:
            return "请求成功"
        case .failed:
            return "上传失败"
        }
    }

    private func detailText(for record: UploadDiagnosticRecord) -> String {
        var parts = [ByteCountFormatter.string(fromByteCount: Int64(record.byteCount), countStyle: .file)]
        if let endpoint = record.endpoint {
            parts.append(endpoint)
        }
        if let httpStatus = record.httpStatus {
            parts.append("HTTP \(httpStatus)")
        }
        if let duration = record.durationMilliseconds {
            parts.append("\(duration) ms")
        }
        if let errorDescription = record.errorDescription {
            parts.append(errorDescription)
        }
        return parts.joined(separator: " · ")
    }

    private func statusSymbol(for status: UploadDiagnosticStatus) -> String {
        switch status {
        case .uploading: "arrow.triangle.2.circlepath"
        case .succeeded: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private func statusColor(for status: UploadDiagnosticStatus) -> Color {
        switch status {
        case .uploading: .secondary
        case .succeeded: .green
        case .failed: .red
        }
    }
}

extension Notification.Name {
    static let uploadDiagnosticsChanged = Notification.Name("uploadDiagnosticsChanged")
}
