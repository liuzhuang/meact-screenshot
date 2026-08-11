import CoreGraphics
import XCTest
@testable import StitcherKit

final class FeedCardModelContractTests: XCTestCase {
    func testLetterboxGeometryUsesFixedCanvasAndNearestEvenRounding() throws {
        let geometry = try FeedCardModelContract.letterboxGeometry(
            sourcePixelSize: CGSize(width: 2_688, height: 1_597)
        )

        XCTAssertEqual(FeedCardModelContract.canvasWidth, 1_344)
        XCTAssertEqual(FeedCardModelContract.canvasHeight, 800)
        XCTAssertEqual(FeedCardModelContract.paddingColor, 114)
        XCTAssertEqual(geometry.scale, 0.5, accuracy: 0.000_001)
        XCTAssertEqual(geometry.resizedWidth, 1_344)
        XCTAssertEqual(geometry.resizedHeight, 798)
        XCTAssertEqual(geometry.padX, 0)
        XCTAssertEqual(geometry.padY, 1)
    }

    func testLetterboxGeometryPlacesOddRemainderOnRightAndBottom() throws {
        let geometry = try FeedCardModelContract.letterboxGeometry(
            sourcePixelSize: CGSize(width: 2_688, height: 1_598)
        )

        XCTAssertEqual(geometry.resizedWidth, 1_344)
        XCTAssertEqual(geometry.resizedHeight, 799)
        XCTAssertEqual(geometry.padX, 0)
        XCTAssertEqual(geometry.padY, 0)
    }

    func testDecodeReturnsEveryRowInLogicalBottomLeftCoordinates() throws {
        let results = try FeedCardModelContract.decode(
            coordinates: [
                [0.5, 0.5, 0.5, 0.5],
                [0.25, 0.25, 0.25, 0.25],
            ],
            confidence: [confidenceRow(score: 0.9), confidenceRow(score: 0.8)],
            sourcePixelSize: CGSize(width: 1_344, height: 800),
            targetLogicalSize: CGSize(width: 672, height: 400)
        )

        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].confidence, 0.9)
        XCTAssertEqual(results[0].rect.minX, 168, accuracy: 0.000_001)
        XCTAssertEqual(results[0].rect.minY, 100, accuracy: 0.000_001)
        XCTAssertEqual(results[0].rect.width, 336, accuracy: 0.000_001)
        XCTAssertEqual(results[0].rect.height, 200, accuracy: 0.000_001)
        XCTAssertEqual(results[1].confidence, 0.8)
        XCTAssertEqual(results[1].rect.minX, 84, accuracy: 0.000_001)
        XCTAssertEqual(results[1].rect.minY, 250, accuracy: 0.000_001)
        XCTAssertEqual(results[1].rect.width, 168, accuracy: 0.000_001)
        XCTAssertEqual(results[1].rect.height, 100, accuracy: 0.000_001)
    }

    func testDecodeSortsByConfidenceAndUsesDefaultLimit() throws {
        let coordinate = [0.5, 0.5, 0.25, 0.25]
        let results = try FeedCardModelContract.decode(
            coordinates: [coordinate, coordinate, coordinate, coordinate, coordinate, coordinate],
            confidence: [0.2, 0.9, 0.4, 0.8, 0.7, 0.6].map(confidenceRow),
            sourcePixelSize: CGSize(width: 1_344, height: 800),
            targetLogicalSize: CGSize(width: 1_344, height: 800)
        )

        XCTAssertEqual(results.map(\.confidence), [0.9, 0.8, 0.7, 0.6])
    }

    func testDecodeAcceptsZeroFilledAdditionalConfidenceColumns() throws {
        var scores = confidenceRow(score: 0.75)
        scores[79] = -1e-6

        let results = try FeedCardModelContract.decode(
            coordinates: [[0.5, 0.5, 0.25, 0.25]],
            confidence: [scores],
            sourcePixelSize: CGSize(width: 1_344, height: 800),
            targetLogicalSize: CGSize(width: 1_344, height: 800)
        )

        XCTAssertEqual(results.map(\.confidence), [0.75])
    }

    func testDecodeRejectsNonZeroAdditionalConfidenceColumn() {
        var scores = confidenceRow(score: 0.75)
        scores[1] = 1.1e-6

        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [[0.5, 0.5, 0.25, 0.25]],
                confidence: [scores],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800)
            )
        ) { error in
            XCTAssertEqual(
                error as? FeedCardModelContractError,
                .nonZeroConfidencePadding
            )
        }
    }

    func testDecodeRejectsMismatchedRowCounts() {
        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [[0.5, 0.5, 0.25, 0.25]],
                confidence: [],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800)
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .mismatchedOutputRows)
        }
    }

    func testDecodeRejectsCoordinateRowsWithoutFourColumns() {
        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [[0.5, 0.5, 0.25]],
                confidence: [confidenceRow(score: 0.75)],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800)
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .invalidCoordinatesShape)
        }
    }

    func testDecodeRejectsConfidenceRowsWithoutEightyColumns() {
        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [[0.5, 0.5, 0.25, 0.25]],
                confidence: [[Double](repeating: 0, count: 79)],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800)
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .invalidConfidenceShape)
        }
    }

    func testDecodeRejectsNonFiniteCoordinatesAndConfidence() {
        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [[Double.nan, 0.5, 0.25, 0.25]],
                confidence: [confidenceRow(score: 0.75)],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800)
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .nonFiniteOutput)
        }

        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [[0.5, 0.5, 0.25, 0.25]],
                confidence: [confidenceRow(score: .infinity)],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800)
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .nonFiniteOutput)
        }
    }

    func testDecodeDropsBoxesWithinFourPixelsOfEverySourceEdge() throws {
        let results = try FeedCardModelContract.decode(
            coordinates: [
                [0.5, 0.0625, 0.25, 0.125],
                [0.5, 0.9375, 0.25, 0.125],
                [0.125, 0.5, 0.25, 0.25],
                [0.875, 0.5, 0.25, 0.25],
                [0.5, 0.5, 0.25, 0.25],
            ],
            confidence: [0.99, 0.98, 0.97, 0.96, 0.5].map(confidenceRow),
            sourcePixelSize: CGSize(width: 1_344, height: 800),
            targetLogicalSize: CGSize(width: 1_344, height: 800)
        )

        XCTAssertEqual(results.map(\.confidence), [0.5])
    }

    func testDecodeRestoresWideSourceLetterboxCoordinates() throws {
        let results = try FeedCardModelContract.decode(
            coordinates: [[0.446_428_571_428_571_45, 0.5, 0.595_238_095_238_095_2, 0.375]],
            confidence: [confidenceRow(score: 0.9)],
            sourcePixelSize: CGSize(width: 2_688, height: 800),
            targetLogicalSize: CGSize(width: 1_344, height: 400)
        )

        let rect = try XCTUnwrap(results.first?.rect)
        XCTAssertEqual(rect.minX, 200, accuracy: 0.000_001)
        XCTAssertEqual(rect.minY, 50, accuracy: 0.000_001)
        XCTAssertEqual(rect.width, 800, accuracy: 0.000_001)
        XCTAssertEqual(rect.height, 300, accuracy: 0.000_001)
    }

    func testDecodeRestoresTallSourceLetterboxCoordinates() throws {
        let results = try FeedCardModelContract.decode(
            coordinates: [[0.473_214_285_714_285_7, 0.5, 0.297_619_047_619_047_6, 0.5]],
            confidence: [confidenceRow(score: 0.9)],
            sourcePixelSize: CGSize(width: 1_344, height: 1_600),
            targetLogicalSize: CGSize(width: 672, height: 800)
        )

        let rect = try XCTUnwrap(results.first?.rect)
        XCTAssertEqual(rect.minX, 100, accuracy: 0.000_001)
        XCTAssertEqual(rect.minY, 200, accuracy: 0.000_001)
        XCTAssertEqual(rect.width, 400, accuracy: 0.000_001)
        XCTAssertEqual(rect.height, 400, accuracy: 0.000_001)
    }

    func testDecodeAllowsNoDetections() throws {
        let results = try FeedCardModelContract.decode(
            coordinates: [],
            confidence: [],
            sourcePixelSize: CGSize(width: 1_344, height: 800),
            targetLogicalSize: CGSize(width: 1_344, height: 800)
        )

        XCTAssertTrue(results.isEmpty)
    }

    func testDecodeRejectsInvalidSizesAndLimit() {
        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [],
                confidence: [],
                sourcePixelSize: CGSize(width: 0, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800)
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .invalidSourcePixelSize)
        }

        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [],
                confidence: [],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: CGFloat.infinity, height: 800)
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .invalidTargetLogicalSize)
        }

        XCTAssertThrowsError(
            try FeedCardModelContract.decode(
                coordinates: [],
                confidence: [],
                sourcePixelSize: CGSize(width: 1_344, height: 800),
                targetLogicalSize: CGSize(width: 1_344, height: 800),
                limit: -1
            )
        ) { error in
            XCTAssertEqual(error as? FeedCardModelContractError, .invalidLimit)
        }
    }

    private func confidenceRow(score: Double) -> [Double] {
        [score] + [Double](repeating: 0, count: 79)
    }
}
