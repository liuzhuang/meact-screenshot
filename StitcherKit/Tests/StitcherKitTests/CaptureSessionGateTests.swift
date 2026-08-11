import XCTest
@testable import StitcherKit

/// 验证结束后可开启新会话，同时旧 Token 永远不能通过当前会话的异步回调校验。
final class CaptureSessionGateTests: XCTestCase {
    /// 活动会话拒绝第二次 begin，end 后才允许下一轮开始。
    func testGateAllowsNewSessionAfterEnd() {
        var gate = CaptureSessionGate()

        XCTAssertTrue(gate.begin())
        XCTAssertFalse(gate.begin())

        gate.end()

        XCTAssertTrue(gate.begin())
    }

    /// 新会话创建后，上一会话 Token 不能通过接受检查。
    func testGateRejectsTokenFromEndedSessionAfterRestart() throws {
        var gate = CaptureSessionGate()

        XCTAssertTrue(gate.begin())
        let oldToken = try XCTUnwrap(gate.currentToken)
        gate.end()
        XCTAssertTrue(gate.begin())
        let newToken = try XCTUnwrap(gate.currentToken)

        XCTAssertFalse(gate.accepts(oldToken))
        XCTAssertTrue(gate.accepts(newToken))
    }

    /// 单独调用 end 即应使当前 Token 失效，无需等待下一次 begin。
    func testGateEndInvalidatesCurrentToken() throws {
        var gate = CaptureSessionGate()
        XCTAssertTrue(gate.begin())
        let token = try XCTUnwrap(gate.currentToken)

        gate.end()

        XCTAssertFalse(gate.accepts(token))
        XCTAssertNil(gate.currentToken)
    }
}
