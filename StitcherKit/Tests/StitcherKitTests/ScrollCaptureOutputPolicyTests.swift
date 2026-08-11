import XCTest
@testable import StitcherKit

/// 防止“下载”意外触发上传，同时保证完成与下载两条出口都保留可回放诊断。
final class ScrollCaptureOutputPolicyTests: XCTestCase {
    /// 下载出口保留诊断，但必须关闭上传。
    func testDownloadRecordsDiagnosticsWithoutUploading() {
        XCTAssertTrue(ScrollCaptureOutputPolicy.download.recordsDiagnostics)
        XCTAssertFalse(ScrollCaptureOutputPolicy.download.uploads)
    }

    /// 完成出口同时保留诊断与既有上传行为。
    func testCompletionKeepsDiagnosticsAndUploadBehavior() {
        XCTAssertTrue(ScrollCaptureOutputPolicy.completion.recordsDiagnostics)
        XCTAssertTrue(ScrollCaptureOutputPolicy.completion.uploads)
    }
}
