/// 完成截屏与下载共享诊断落盘，但只有完成动作继续上传，下载始终保留为纯本地导出。
public struct ScrollCaptureOutputPolicy: Equatable, Sendable {
    public let recordsDiagnostics: Bool
    public let uploads: Bool

    public static let completion = ScrollCaptureOutputPolicy(
        recordsDiagnostics: true,
        uploads: true
    )
    public static let download = ScrollCaptureOutputPolicy(
        recordsDiagnostics: true,
        uploads: false
    )

    private init(recordsDiagnostics: Bool, uploads: Bool) {
        self.recordsDiagnostics = recordsDiagnostics
        self.uploads = uploads
    }
}
