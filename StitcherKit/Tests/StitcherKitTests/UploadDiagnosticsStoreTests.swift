import Foundation
import XCTest
@testable import StitcherKit

/// 通过公共读写接口验证上传记录可排障但不泄露自有上传服务的路径与凭据。
final class UploadDiagnosticsStoreTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    /// 开始上传时立即落盘，endpoint 只保留源站，供应用异常退出后继续排查。
    func testBeginPersistsUploadingRecordWithSanitizedEndpoint() throws {
        let id = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let record = try UploadDiagnosticsStore.begin(
            id: id,
            startedAt: startedAt,
            type: "area",
            byteCount: 4_096,
            endpoint: URL(string: "https://api.example.com:8443/api/upload/private-key?token=secret#fragment"),
            baseDirectory: tempRoot
        )

        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.startedAt, startedAt)
        XCTAssertNil(record.completedAt)
        XCTAssertEqual(record.type, "area")
        XCTAssertEqual(record.byteCount, 4_096)
        XCTAssertEqual(record.endpoint, "https://api.example.com:8443")
        XCTAssertEqual(record.status, .uploading)
        XCTAssertNil(record.durationMilliseconds)

        XCTAssertEqual(try UploadDiagnosticsStore.list(baseDirectory: tempRoot), [record])
        XCTAssertEqual(
            UploadDiagnosticsStore.logFileURL(baseDirectory: tempRoot),
            tempRoot.appendingPathComponent("upload-history.json")
        )

        let json = try String(contentsOf: UploadDiagnosticsStore.logFileURL(baseDirectory: tempRoot))
        XCTAssertFalse(json.contains("private-key"))
        XCTAssertFalse(json.contains("token"))
        XCTAssertFalse(json.contains("secret"))
    }

    /// 成功回调应更新原记录而非追加一条，只记录协议无关的 HTTP 状态和耗时。
    func testCompletePersistsSuccessfulResultAndDuration() throws {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        _ = try UploadDiagnosticsStore.begin(
            id: id,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            type: "scroll",
            byteCount: 8_192,
            endpoint: nil,
            baseDirectory: tempRoot
        )

        let completed = try XCTUnwrap(UploadDiagnosticsStore.complete(
            id: id,
            status: .succeeded,
            completedAt: Date(timeIntervalSince1970: 1_700_000_002),
            httpStatus: 201,
            baseDirectory: tempRoot
        ))

        XCTAssertEqual(completed.status, .succeeded)
        XCTAssertEqual(completed.durationMilliseconds, 2_000)
        XCTAssertEqual(completed.httpStatus, 201)
        XCTAssertNil(completed.endpoint)
        XCTAssertNil(completed.errorDomain)
        XCTAssertEqual(try UploadDiagnosticsStore.list(baseDirectory: tempRoot), [completed])
    }

    /// 失败回调保存 NSError 三元组，但错误文案中的完整 URL 与超长尾部不得进入日志。
    func testCompletePersistsBoundedSanitizedError() throws {
        let id = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!
        _ = try UploadDiagnosticsStore.begin(
            id: id,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            type: "area",
            byteCount: 1_024,
            endpoint: URL(string: "https://api.example.com/api/upload/private-key"),
            baseDirectory: tempRoot
        )
        let error = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorTimedOut,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "请求 https://api.example.com/api/upload/private-key?token=secret 超时 "
                    + String(repeating: "x", count: 600)
            ]
        )

        let completed = try XCTUnwrap(UploadDiagnosticsStore.complete(
            id: id,
            status: .failed,
            completedAt: Date(timeIntervalSince1970: 1_700_000_003),
            error: error,
            baseDirectory: tempRoot
        ))

        XCTAssertEqual(completed.status, .failed)
        XCTAssertEqual(completed.errorDomain, NSURLErrorDomain)
        XCTAssertEqual(completed.errorCode, NSURLErrorTimedOut)
        XCTAssertLessThanOrEqual(try XCTUnwrap(completed.errorDescription).count, 500)
        XCTAssertFalse(try XCTUnwrap(completed.errorDescription).contains("private-key"))
        XCTAssertFalse(try XCTUnwrap(completed.errorDescription).contains("token"))
        XCTAssertFalse(try XCTUnwrap(completed.errorDescription).contains("secret"))
        XCTAssertEqual(try UploadDiagnosticsStore.list(baseDirectory: tempRoot), [completed])
    }

    /// 写入超过默认上限时只保留开始时间最新的 100 条。
    func testBeginPrunesOldestRecordAtDefaultLimit() throws {
        let oldestID = UUID()
        for index in 0...UploadDiagnosticsStore.maximumRecordCount {
            _ = try UploadDiagnosticsStore.begin(
                id: index == 0 ? oldestID : UUID(),
                startedAt: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + index)),
                type: "area",
                byteCount: index,
                endpoint: nil,
                baseDirectory: tempRoot
            )
        }

        let records = try UploadDiagnosticsStore.list(baseDirectory: tempRoot)
        XCTAssertEqual(records.count, UploadDiagnosticsStore.maximumRecordCount)
        XCTAssertEqual(records.first?.byteCount, UploadDiagnosticsStore.maximumRecordCount)
        XCTAssertEqual(records.last?.byteCount, 1)
        XCTAssertFalse(records.contains { $0.id == oldestID })
    }

    /// 清空只删除上传历史文件，重复清空也应安全返回。
    func testClearRemovesUploadHistory() throws {
        _ = try UploadDiagnosticsStore.begin(
            type: "area",
            byteCount: 128,
            endpoint: nil,
            baseDirectory: tempRoot
        )

        try UploadDiagnosticsStore.clear(baseDirectory: tempRoot)
        try UploadDiagnosticsStore.clear(baseDirectory: tempRoot)

        XCTAssertTrue(try UploadDiagnosticsStore.list(baseDirectory: tempRoot).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: UploadDiagnosticsStore.logFileURL(baseDirectory: tempRoot).path
        ))
    }

    /// 多个网络任务同时开始时，读改写必须串行化，不能用后一次快照覆盖前一次记录。
    func testConcurrentBeginDoesNotLoseRecords() throws {
        let errorLock = NSLock()
        var capturedErrors: [Error] = []

        DispatchQueue.concurrentPerform(iterations: 20) { index in
            do {
                _ = try UploadDiagnosticsStore.begin(
                    type: "area",
                    byteCount: index,
                    endpoint: nil,
                    baseDirectory: tempRoot
                )
            } catch {
                errorLock.lock()
                capturedErrors.append(error)
                errorLock.unlock()
            }
        }

        XCTAssertTrue(capturedErrors.isEmpty)
        let records = try UploadDiagnosticsStore.list(baseDirectory: tempRoot)
        XCTAssertEqual(records.count, 20)
        XCTAssertEqual(Set(records.map(\.byteCount)), Set(0..<20))
    }
}
