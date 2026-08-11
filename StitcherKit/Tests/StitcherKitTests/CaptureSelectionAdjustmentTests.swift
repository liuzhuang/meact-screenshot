import CoreGraphics
import XCTest
@testable import StitcherKit

/// 覆盖八向手柄命中、移动/缩放、最小尺寸和边界夹取，防止选区拖拽越界或翻转。
final class CaptureSelectionAdjustmentTests: XCTestCase {
    private let selection = CGRect(x: 100, y: 80, width: 200, height: 120)
    private let bounds = CGRect(x: 0, y: 0, width: 500, height: 400)

    /// 八个手柄的绘制中心都应能命中对应缩放方向。
    func testHandlePointsAndHitTestingCoverAllEightDirections() {
        let expected: [(CaptureSelectionResizeHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: 100, y: 200)),
            (.top, CGPoint(x: 200, y: 200)),
            (.topRight, CGPoint(x: 300, y: 200)),
            (.right, CGPoint(x: 300, y: 140)),
            (.bottomRight, CGPoint(x: 300, y: 80)),
            (.bottom, CGPoint(x: 200, y: 80)),
            (.bottomLeft, CGPoint(x: 100, y: 80)),
            (.left, CGPoint(x: 100, y: 140)),
        ]

        for (handle, point) in expected {
            XCTAssertEqual(CaptureSelectionGeometry.handlePoint(for: handle, in: selection), point)
            XCTAssertEqual(
                CaptureSelectionGeometry.action(at: point, in: selection),
                .resize(handle)
            )
        }
    }

    /// 手柄命中优先于移动，选区外且非手柄点不产生动作。
    func testHitTestingPrefersHandleThenMoveAndRejectsOutsidePoint() {
        XCTAssertEqual(
            CaptureSelectionGeometry.action(at: CGPoint(x: 104, y: 196), in: selection),
            .resize(.topLeft)
        )
        XCTAssertEqual(
            CaptureSelectionGeometry.action(at: CGPoint(x: 180, y: 130), in: selection),
            .move
        )
        XCTAssertNil(
            CaptureSelectionGeometry.action(at: CGPoint(x: 40, y: 40), in: selection)
        )
    }

    /// 即使选区已达最小尺寸，中心拖动仍应保持尺寸并移动。
    func testMinimumSelectionCanMoveFromItsCenter() {
        let minimumSelection = CGRect(x: 100, y: 80, width: 10, height: 10)

        XCTAssertEqual(
            CaptureSelectionGeometry.action(at: CGPoint(x: 105, y: 85), in: minimumSelection),
            .move
        )
    }

    /// 最小选区手柄命中区重叠时，精确中心仍须选择对应手柄。
    func testMinimumSelectionExactHandleCentersSelectTheirHandles() {
        let minimumSelection = CGRect(x: 100, y: 80, width: 10, height: 10)

        for handle in CaptureSelectionResizeHandle.allCases {
            let point = CaptureSelectionGeometry.handlePoint(for: handle, in: minimumSelection)
            XCTAssertEqual(
                CaptureSelectionGeometry.action(at: point, in: minimumSelection),
                .resize(handle)
            )
        }
    }

    /// 重叠命中区按距离选最近手柄，无论指针位于选区内外。
    func testOverlappingHandleHitRegionsChooseNearestHandleInsideAndOutsideSelection() {
        let minimumSelection = CGRect(x: 100, y: 80, width: 10, height: 10)

        XCTAssertEqual(
            CaptureSelectionGeometry.action(at: CGPoint(x: 104, y: 89), in: minimumSelection),
            .resize(.top)
        )
        XCTAssertEqual(
            CaptureSelectionGeometry.action(at: CGPoint(x: 104, y: 92), in: minimumSelection),
            .resize(.top)
        )
    }

    /// 整体移动保持宽高，并在屏幕四边分别停止而不越界。
    func testMovePreservesSizeAndStopsAtEveryBoundary() {
        let session = CaptureSelectionAdjustmentSession(
            action: .move,
            initialRect: selection,
            initialPoint: CGPoint(x: 180, y: 130)
        )

        XCTAssertEqual(
            session.rect(at: CGPoint(x: 230, y: 160), within: bounds),
            CGRect(x: 150, y: 110, width: 200, height: 120)
        )
        XCTAssertEqual(
            session.rect(at: CGPoint(x: -500, y: -500), within: bounds),
            CGRect(x: 0, y: 0, width: 200, height: 120)
        )
        XCTAssertEqual(
            session.rect(at: CGPoint(x: 900, y: 900), within: bounds),
            CGRect(x: 300, y: 280, width: 200, height: 120)
        )
    }

    /// 每个手柄只改变其负责的边，未选中的边必须保持起始值。
    func testEveryResizeHandleChangesOnlyItsSelectedEdges() {
        let cases: [(CaptureSelectionResizeHandle, CGPoint, CGRect)] = [
            (.topLeft, CGPoint(x: 70, y: 240), CGRect(x: 70, y: 80, width: 230, height: 160)),
            (.top, CGPoint(x: 230, y: 240), CGRect(x: 100, y: 80, width: 200, height: 160)),
            (.topRight, CGPoint(x: 340, y: 240), CGRect(x: 100, y: 80, width: 240, height: 160)),
            (.right, CGPoint(x: 340, y: 170), CGRect(x: 100, y: 80, width: 240, height: 120)),
            (.bottomRight, CGPoint(x: 340, y: 50), CGRect(x: 100, y: 50, width: 240, height: 150)),
            (.bottom, CGPoint(x: 230, y: 50), CGRect(x: 100, y: 50, width: 200, height: 150)),
            (.bottomLeft, CGPoint(x: 70, y: 50), CGRect(x: 70, y: 50, width: 230, height: 150)),
            (.left, CGPoint(x: 70, y: 170), CGRect(x: 70, y: 80, width: 230, height: 120)),
        ]

        for (handle, currentPoint, expected) in cases {
            let session = CaptureSelectionAdjustmentSession(
                action: .resize(handle),
                initialRect: selection,
                initialPoint: CaptureSelectionGeometry.handlePoint(for: handle, in: selection)
            )
            assertEdges(
                of: session.rect(at: currentPoint, within: bounds),
                equal: expected,
                caseName: "\(handle)"
            )
        }
    }

    /// 向屏幕外拖动任一边时，新选区都应夹在 bounds 内。
    func testResizeClampsAtEveryScreenBoundary() {
        let cases: [(CaptureSelectionResizeHandle, CGPoint, CGRect)] = [
            (.left, CGPoint(x: -100, y: 140), CGRect(x: 0, y: 80, width: 300, height: 120)),
            (.right, CGPoint(x: 900, y: 140), CGRect(x: 100, y: 80, width: 400, height: 120)),
            (.top, CGPoint(x: 200, y: 900), CGRect(x: 100, y: 80, width: 200, height: 320)),
            (.bottom, CGPoint(x: 200, y: -100), CGRect(x: 100, y: 0, width: 200, height: 200)),
        ]

        for (handle, currentPoint, expected) in cases {
            let session = CaptureSelectionAdjustmentSession(
                action: .resize(handle),
                initialRect: selection,
                initialPoint: CaptureSelectionGeometry.handlePoint(for: handle, in: selection)
            )
            assertEdges(
                of: session.rect(at: currentPoint, within: bounds),
                equal: expected,
                caseName: "\(handle) screen boundary"
            )
        }
    }

    /// 单边缩放达到最小尺寸后停止，不能越过对边造成矩形翻转。
    func testEveryEdgeStopsAtMinimumSizeWithoutFlipping() {
        let cases: [(CaptureSelectionResizeHandle, CGPoint, CGRect)] = [
            (.left, CGPoint(x: 500, y: 140), CGRect(x: 290, y: 80, width: 10, height: 120)),
            (.right, CGPoint(x: -100, y: 140), CGRect(x: 100, y: 80, width: 10, height: 120)),
            (.top, CGPoint(x: 200, y: -100), CGRect(x: 100, y: 80, width: 200, height: 10)),
            (.bottom, CGPoint(x: 200, y: 500), CGRect(x: 100, y: 190, width: 200, height: 10)),
        ]

        for (handle, currentPoint, expected) in cases {
            let session = CaptureSelectionAdjustmentSession(
                action: .resize(handle),
                initialRect: selection,
                initialPoint: CaptureSelectionGeometry.handlePoint(for: handle, in: selection)
            )
            assertEdges(
                of: session.rect(at: currentPoint, within: bounds),
                equal: expected,
                caseName: "\(handle) minimum size"
            )
        }
    }

    /// 四角缩放同时遵守水平与垂直最小尺寸约束。
    func testEveryCornerCombinesHorizontalAndVerticalMinimumSizeRules() {
        let cases: [(CaptureSelectionResizeHandle, CGPoint, CGRect)] = [
            (.topLeft, CGPoint(x: 500, y: -100), CGRect(x: 290, y: 80, width: 10, height: 10)),
            (.topRight, CGPoint(x: -100, y: -100), CGRect(x: 100, y: 80, width: 10, height: 10)),
            (.bottomRight, CGPoint(x: -100, y: 500), CGRect(x: 100, y: 190, width: 10, height: 10)),
            (.bottomLeft, CGPoint(x: 500, y: 500), CGRect(x: 290, y: 190, width: 10, height: 10)),
        ]

        for (handle, currentPoint, expected) in cases {
            let session = CaptureSelectionAdjustmentSession(
                action: .resize(handle),
                initialRect: selection,
                initialPoint: CaptureSelectionGeometry.handlePoint(for: handle, in: selection)
            )
            assertEdges(
                of: session.rect(at: currentPoint, within: bounds),
                equal: expected,
                caseName: "\(handle) combined minimum size"
            )
        }
    }

    /// 按调用方声明的变化边集合检查新旧矩形，集中表达“只改选中边”的不变量。
    private func assertEdges(
        of actual: CGRect,
        equal expected: CGRect,
        caseName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.minX, expected.minX, "\(caseName) minX", file: file, line: line)
        XCTAssertEqual(actual.maxX, expected.maxX, "\(caseName) maxX", file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, "\(caseName) minY", file: file, line: line)
        XCTAssertEqual(actual.maxY, expected.maxY, "\(caseName) maxY", file: file, line: line)
    }
}
