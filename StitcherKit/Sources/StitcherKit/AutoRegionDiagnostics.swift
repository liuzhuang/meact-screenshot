import AppKit
import CoreGraphics
import Foundation

// MARK: - Coordinate space & outcomes

/// 结构化矩形必须显式标注坐标空间，禁止靠字段名猜测。
public enum AutoRegionCoordinateSpace: String, Codable, Sendable {
    case analysisLocalLogicalBottomLeft
    case screenLocalLogicalBottomLeft
    case imagePhysicalTopLeft
}

public enum AutoRegionAnalysisOutcome: String, Codable, Sendable {
    case candidatesProduced
    case noCandidates
    case inputPreparationFailed
    case ocrFailed
    case controllerTimeout
    case engineError
}

public enum AutoRegionInteractionOutcome: String, Codable, Sendable {
    case candidatePointerConfirmed
    case candidateKeyboardConfirmed
    case candidateAdjustedAndCompleted
    case candidateDismissedToManual
    case manualSelectionCompleted
    case cancelled
    case noFurtherAction
}

public enum AutoRegionPresentationFailure: String, Codable, Sendable {
    case controllerTimeout
    case staleToken
    case manualSelectionAlreadyStarted
    case scrollCaptureStarted
    case windowHidden
    case emptyResult
    case engineError
}

public enum AutoRegionPrimaryPath: String, Codable, Sendable {
    case anchorBand
    case rectangle
    case objectness
    case attentionText
    case ocrFallback
}

public enum AutoRegionPathSelectionReason: String, Codable, Sendable {
    case rectanglePreferredOverShortAnchor
    case anchorAvailable
    case rectangleAvailable
    case objectnessAvailable
    case attentionAvailable
    case allVisualPathsEmpty
    case visualPathIneligibleFallbackToOCR
}

// MARK: - Codable helpers

public struct AutoRegionDiagRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var coordinateSpace: AutoRegionCoordinateSpace

    public init(_ rect: CGRect, space: AutoRegionCoordinateSpace) {
        x = Double(rect.origin.x)
        y = Double(rect.origin.y)
        width = Double(rect.size.width)
        height = Double(rect.size.height)
        coordinateSpace = space
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

public struct AutoRegionDiagSize: Codable, Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(_ size: CGSize) {
        width = Double(size.width)
        height = Double(size.height)
    }

    public init(width: Int, height: Int) {
        self.width = Double(width)
        self.height = Double(height)
    }
}

public struct AutoRegionDiagError: Codable, Equatable, Sendable {
    public var stage: String
    public var operation: String
    public var errorDomain: String?
    public var errorCode: Int?
    public var outcome: String
    public var message: String

    public init(
        stage: String,
        operation: String,
        outcome: String,
        message: String,
        errorDomain: String? = nil,
        errorCode: Int? = nil
    ) {
        self.stage = stage
        self.operation = operation
        self.errorDomain = errorDomain
        self.errorCode = errorCode
        self.outcome = outcome
        self.message = message
    }
}

// MARK: - Stage payloads

public struct AutoRegionOCRBoxDiag: Codable, Equatable, Sendable {
    public var boxID: String
    public var rect: AutoRegionDiagRect
    public var characterCount: Int?
    public var confidence: Double?
}

public struct AutoRegionOCRDiagnostics: Codable, Equatable, Sendable {
    public var sourceFile: String = "AutoRegionImageAnalyzer.swift"
    public var durationMs: Double = 0
    public var rawObservationCount: Int = 0
    public var emptyTextFilteredCount: Int = 0
    public var textBoxCount: Int = 0
    public var boxes: [AutoRegionOCRBoxDiag] = []
    public var error: AutoRegionDiagError?
}

public struct AutoRegionVisualCueDiag: Codable, Equatable, Sendable {
    public var kind: String
    public var rect: AutoRegionDiagRect

    public init(kind: String, rect: AutoRegionDiagRect) {
        self.kind = kind
        self.rect = rect
    }
}

public struct AutoRegionBackgroundComponentDiag: Codable, Equatable, Sendable {
    public var componentID: String
    public var pixelCount: Int
    public var sampleBounds: AutoRegionDiagRect?
    public var mappedRect: AutoRegionDiagRect
    public var seedRGB: [Int]?
    public var usedInTop8: Bool
}

public struct AutoRegionBackgroundDiagnostics: Codable, Equatable, Sendable {
    public var sourceFile: String = "AutoRegionBackgroundSegmenter.swift"
    public var durationMs: Double = 0
    public var sampleWidth: Int = 0
    public var sampleHeight: Int = 0
    public var minimumArea: Int = 0
    public var connectedComponentCount: Int = 0
    public var filteredByAreaCount: Int = 0
    public var filteredByMappedSizeCount: Int = 0
    public var qualifiedBeforeTop12: Int = 0
    public var top12: [AutoRegionBackgroundComponentDiag] = []
    public var finalCueCount: Int = 0
}

public struct AutoRegionVisionStageDiagnostics: Codable, Equatable, Sendable {
    public var stage: String
    public var durationMs: Double = 0
    public var status: String = "requestSucceededNoObservation"
    public var rawObservationCount: Int = 0
    public var salientObjectCount: Int = 0
    public var retainedCount: Int = 0
    public var filteredByNullRect: Int = 0
    public var filteredByMinimumSize: Int = 0
    public var droppedByTypeLimit: Int = 0
    public var errorDomain: String?
    public var errorCode: Int?
}

public struct AutoRegionVisualResizeDiagnostics: Codable, Equatable, Sendable {
    public var originalPixelSize: AutoRegionDiagSize
    public var targetPixelSize: AutoRegionDiagSize
    public var didScale: Bool
    public var fellBackToOriginal: Bool
}

public struct AutoRegionVisualWaitDiagnostics: Codable, Equatable, Sendable {
    public var visualTaskStartedAtElapsedMs: Double = 0
    public var ocrCompletedAtElapsedMs: Double = 0
    public var waitStartedAtElapsedMs: Double = 0
    public var waitDurationMs: Double = 0
    public var completedBeforeDeadline: Bool = true
    public var usedByPicker: [String: Int] = [:]
}

public struct AutoRegionAnalysisDiagnostics: Codable, Equatable, Sendable {
    public var sourceFiles: [String] = [
        "AutoRegionImageAnalyzer.swift",
        "AutoRegionBackgroundSegmenter.swift"
    ]
    public var ocr: AutoRegionOCRDiagnostics = AutoRegionOCRDiagnostics()
    public var background: AutoRegionBackgroundDiagnostics = AutoRegionBackgroundDiagnostics()
    public var visualResize: AutoRegionVisualResizeDiagnostics?
    public var visionStages: [AutoRegionVisionStageDiagnostics] = []
    public var visualCues: [AutoRegionVisualCueDiag]?
    public var visualWait: AutoRegionVisualWaitDiagnostics = AutoRegionVisualWaitDiagnostics()
    public var textBoxesUsedByPicker: Int = 0
    public var visualCuesUsedByPicker: Int = 0
}

public struct AutoRegionPathProposalDiag: Codable, Equatable, Sendable {
    public var proposalID: String
    public var path: AutoRegionPrimaryPath
    public var rect: AutoRegionDiagRect
    public var confidence: Double
    public var rankingScore: Double?
    public var reason: String?
}

public struct AutoRegionPathDiagnostics: Codable, Equatable, Sendable {
    public var path: AutoRegionPrimaryPath
    public var startedAtElapsedMs: Double = 0
    public var endedAtElapsedMs: Double = 0
    public var proposalCount: Int = 0
    public var proposals: [AutoRegionPathProposalDiag] = []
    public var outcome: String = "empty"
    public var rejectReason: String?
    public var details: [String: String] = [:]
}

public struct AutoRegionProposalStageDiag: Codable, Equatable, Sendable {
    public var proposalID: String
    public var stage: String
    public var rect: AutoRegionDiagRect?
    public var confidence: Double?
    public var rankingScore: Double?
    public var status: String
    public var reason: String?
    public var replacedBy: String?
}

public struct AutoRegionPickerDiagnostics: Codable, Equatable, Sendable {
    public var sourceFile: String = "AutoRegionPicker.swift"
    public var bounds: AutoRegionDiagRect?
    public var inputOCRBoxCount: Int = 0
    public var filteredOCRBoxCount: Int = 0
    public var cueCounts: [String: Int] = [:]
    public var limit: Int = 4
    public var entryRejectReason: String?
    public var paths: [AutoRegionPathDiagnostics] = []
    public var selectedPath: AutoRegionPrimaryPath?
    public var pathSelectionReason: AutoRegionPathSelectionReason?
    public var proposalStages: [AutoRegionProposalStageDiag] = []
    public var finalCandidates: [AutoRegionPathProposalDiag] = []
}

public struct AutoRegionPresentedCandidateDiag: Codable, Equatable, Sendable {
    public var index: Int
    public var proposalID: String?
    public var engineLocalRect: AutoRegionDiagRect
    public var screenLocalRect: AutoRegionDiagRect
    public var confidence: Double

    public init(
        index: Int,
        proposalID: String?,
        engineLocalRect: AutoRegionDiagRect,
        screenLocalRect: AutoRegionDiagRect,
        confidence: Double
    ) {
        self.index = index
        self.proposalID = proposalID
        self.engineLocalRect = engineLocalRect
        self.screenLocalRect = screenLocalRect
        self.confidence = confidence
    }
}

public struct AutoRegionPresentationDiagnostics: Codable, Equatable, Sendable {
    public var sourceFile: String = "CaptureWindowController.swift"
    public var engineCompletedBeforeControllerTimeout: Bool = true
    public var engineResultCount: Int = 0
    public var presented: Bool = false
    public var failureReason: AutoRegionPresentationFailure?
    public var candidates: [AutoRegionPresentedCandidateDiag] = []
}

public struct AutoRegionInteractionDiagnostics: Codable, Equatable, Sendable {
    public var sourceFile: String = "CaptureWindowController.swift"
    public var candidateIndex: Int?
    public var originalCandidateRect: AutoRegionDiagRect?
    public var confirmationSource: String?
    public var confirmationAction: String?
    public var finalSelectionRect: AutoRegionDiagRect?
    public var edgeDeltas: [String: Double]?
    public var switchedToManual: Bool = false
    public var cancelled: Bool = false
    public var captureDispatched: Bool = false
}

public struct AutoRegionInputDiagnostics: Codable, Equatable, Sendable {
    public var sourceFile: String = "CaptureWindowController.swift"
    public var targetDisplayID: UInt32?
    public var backingScaleFactor: Double?
    public var screenLogicalRect: AutoRegionDiagRect?
    public var screenImagePixelSize: AutoRegionDiagSize?
    public var sourceWindowRectInScreen: AutoRegionDiagRect?
    public var analysisTargetSize: AutoRegionDiagSize?
    public var analysisImagePixelSize: AutoRegionDiagSize?
    public var scaleX: Double?
    public var scaleY: Double?
    public var analysisOffsetInScreen: [String: Double]?
    public var sourceBundleIdentifier: String?
    public var preparationFailure: String?
}

public struct AutoRegionConfigurationSnapshot: Codable, Equatable, Sendable {
    public var controllerOuterTimeoutSeconds: Double = 5
    public var engineDefaultLimit: Int = 4
    public var engineVisualCueTimeoutSeconds: Double = 0.8
    public var analyzerOCRLanguages: [String] = ["zh-Hans", "en-US"]
    public var analyzerUsesLanguageCorrection: Bool = true
    public var analyzerRecognitionLevel: String = "accurate"
    public var analyzerVisualMaxDimension: Int = 1280
    public var rectangleMaximumObservations: Int = 8
    public var rectangleMinimumConfidence: Double = 0.35
    public var rectangleMinimumSize: Double = 0.08
    public var rectangleMinimumAspectRatio: Double = 0.12
    public var backgroundMaxDimension: Int = 110
    public var backgroundColorTolerance: Int = 18
    public var backgroundMinimumAreaRatio: Double = 0.012
    public var pickerHorizontalPadding: Double = 20
    public var pickerVerticalPadding: Double = 12
}

public struct AutoRegionArtifactDiagnostics: Codable, Equatable, Sendable {
    public var analysisInput: String?
    public var decisionOverlay: String?
    public var outcomeOverlay: String?
    /// 用户最终截取并上传/复制/下载的真实 PNG，不是叠图标注。
    public var finalResult: String?
    public var decisionOverlayScale: Double?
    public var outcomeOverlayScale: Double?
    public var reportHTML: String?
}

public struct AutoRegionRunSummary: Codable, Equatable, Sendable {
    public var schemaVersion: Int = 1
    public var runID: String
    public var startedAt: String
    public var finishedAt: String?
    public var durationMs: Double?
    public var appVersion: String?
    public var buildNumber: String?
    public var osVersion: String?
    public var buildConfiguration: String?
    public var diagnosticsEnabled: Bool = true
    public var analysisOutcome: AutoRegionAnalysisOutcome?
    public var interactionOutcome: AutoRegionInteractionOutcome?
    public var input: AutoRegionInputDiagnostics = AutoRegionInputDiagnostics()
    public var configuration: AutoRegionConfigurationSnapshot = AutoRegionConfigurationSnapshot()
    public var analysis: AutoRegionAnalysisDiagnostics = AutoRegionAnalysisDiagnostics()
    public var picker: AutoRegionPickerDiagnostics = AutoRegionPickerDiagnostics()
    public var presentation: AutoRegionPresentationDiagnostics = AutoRegionPresentationDiagnostics()
    public var interaction: AutoRegionInteractionDiagnostics = AutoRegionInteractionDiagnostics()
    public var artifacts: AutoRegionArtifactDiagnostics = AutoRegionArtifactDiagnostics()
    public var errors: [AutoRegionDiagError] = []
}

public struct AutoRegionDiagEvent: Codable, Equatable, Sendable {
    public var runID: String
    public var sequence: Int
    public var timestamp: String
    public var elapsedMs: Double
    public var sourceFile: String
    public var event: String
    public var message: String
    public var fields: [String: String]?
}

// MARK: - Engine / Analyzer diagnostic packages

public struct AutoRegionBackgroundSegmentResult: Equatable {
    public let cues: [AutoRegionVisualCue]
    public let diagnostics: AutoRegionBackgroundDiagnostics

    public init(cues: [AutoRegionVisualCue], diagnostics: AutoRegionBackgroundDiagnostics) {
        self.cues = cues
        self.diagnostics = diagnostics
    }
}

public struct AutoRegionImageAnalysisPackage {
    public let analysis: AutoRegionImageAnalysis
    public let diagnostics: AutoRegionAnalysisDiagnostics

    public init(analysis: AutoRegionImageAnalysis, diagnostics: AutoRegionAnalysisDiagnostics) {
        self.analysis = analysis
        self.diagnostics = diagnostics
    }
}

public struct AutoRegionPickerPackage {
    public let candidates: [AutoRegionPickResult]
    public let diagnostics: AutoRegionPickerDiagnostics

    public init(candidates: [AutoRegionPickResult], diagnostics: AutoRegionPickerDiagnostics) {
        self.candidates = candidates
        self.diagnostics = diagnostics
    }
}

public struct AutoRegionEnginePackage {
    public let candidates: [AutoRegionPickResult]
    public let analysis: AutoRegionAnalysisDiagnostics
    public let picker: AutoRegionPickerDiagnostics

    public init(
        candidates: [AutoRegionPickResult],
        analysis: AutoRegionAnalysisDiagnostics,
        picker: AutoRegionPickerDiagnostics
    ) {
        self.candidates = candidates
        self.analysis = analysis
        self.picker = picker
    }
}

// MARK: - Overlay drawing models

public struct AutoRegionDecisionOverlayModel {
    public var textBoxes: [(id: String, rect: CGRect)] = []
    public var cues: [(id: String, kind: String, rect: CGRect)] = []
    public var proposals: [(id: String, path: String, rect: CGRect, score: Double?)] = []
    public var eligibleIDs: Set<String> = []
    public var suppressedIDs: Set<String> = []
    public var finalIDs: Set<String> = []
}

public struct AutoRegionOutcomeOverlayModel {
    public var engineCandidateRects: [CGRect] = []
    public var presentedRects: [CGRect] = []
    public var finalSelectionRect: CGRect?
    public var edgeDeltas: [String: Double] = [:]
}

// MARK: - Timestamp helpers

public enum AutoRegionDiagnosticsFormatting {
    public static func sourceFileName(fileID: String = #fileID) -> String {
        (fileID as NSString).lastPathComponent
    }

    public static func iso8601LocalTimestamp(from date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
        return formatter.string(from: date)
    }

    public static func consoleTimestamp(from date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS XXX"
        return formatter.string(from: date)
    }

    public static func directoryTimestamp(from date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    public static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    public static func chineseAnalysisOutcome(_ value: AutoRegionAnalysisOutcome?) -> String {
        switch value {
        case .candidatesProduced: return "已生成候选"
        case .noCandidates: return "无候选"
        case .inputPreparationFailed: return "输入准备失败"
        case .ocrFailed: return "OCR 失败"
        case .controllerTimeout: return "外层超时"
        case .engineError: return "引擎错误"
        case .none: return "未知"
        }
    }

    public static func chineseInteractionOutcome(_ value: AutoRegionInteractionOutcome?) -> String {
        switch value {
        case .candidatePointerConfirmed: return "鼠标确认候选"
        case .candidateKeyboardConfirmed: return "数字键确认候选"
        case .candidateAdjustedAndCompleted: return "调整后完成"
        case .candidateDismissedToManual: return "退回手动框选"
        case .manualSelectionCompleted: return "手动框选完成"
        case .cancelled: return "已取消"
        case .noFurtherAction: return "无后续操作"
        case .none: return "未知"
        }
    }
}

// MARK: - Session store

/// 自动拾取开发期诊断会话：目录、事件、摘要、叠图与静态 HTML。
public final class AutoRegionDiagnosticsSession {
    public static let maxRecentSessions = 10
    public static let overlayMaxDimension: CGFloat = 1600

    public let runID: String
    public let directory: URL
    public let startedAt: Date
    private let monotonicStart: CFAbsoluteTime
    private let queue: DispatchQueue
    private var sequence = 0
    private var summary: AutoRegionRunSummary
    private var finished = false
    private var analysisInputImage: CGImage?
    private var decisionModel = AutoRegionDecisionOverlayModel()
    private var outcomeModel = AutoRegionOutcomeOverlayModel()
    /// 真实最终截图 PNG（与上传/复制/下载同一份数据）。
    private var finalResultPNGData: Data?
    /// 内存中的事件列表；磁盘文件按 JSONL 一行一个事件追加。
    private var recordedEvents: [AutoRegionDiagEvent] = []

    public var summarySnapshot: AutoRegionRunSummary {
        queue.sync { summary }
    }
    public var sessionDirectoryURL: URL { directory }

    public static var defaultBaseDirectory: URL {
        FrameExporter.defaultExportURL
            .deletingLastPathComponent()
            .appendingPathComponent("diagnostics/auto-region", isDirectory: true)
    }

    public static func isEnabledInBundle(_ bundle: Bundle = .main) -> Bool {
        guard let value = bundle.object(forInfoDictionaryKey: "AutoRegionDiagnosticsEnabled") else {
            return false
        }
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            return ["1", "true", "YES", "yes"].contains(string)
        }
        return false
    }

    public init(
        runID: String = UUID().uuidString,
        startedAt: Date = Date(),
        baseDirectory: URL = AutoRegionDiagnosticsSession.defaultBaseDirectory,
        appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        buildNumber: String? = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
        buildConfiguration: String? = nil
    ) throws {
        self.runID = runID
        self.startedAt = startedAt
        self.monotonicStart = CFAbsoluteTimeGetCurrent()
        self.queue = DispatchQueue(label: "dev.meact.StitcherKit.auto-region-diagnostics.\(runID)")

        let prefix = AutoRegionDiagnosticsFormatting.directoryTimestamp(from: startedAt)
        let shortID = String(runID.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        let recent = baseDirectory.appendingPathComponent("recent", isDirectory: true)
        self.directory = try Self.uniqueDirectory(
            named: "\(prefix)-\(shortID)",
            inside: recent
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var initial = AutoRegionRunSummary(
            runID: runID,
            startedAt: AutoRegionDiagnosticsFormatting.iso8601LocalTimestamp(from: startedAt)
        )
        initial.appVersion = appVersion
        initial.buildNumber = buildNumber
        initial.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #if DEBUG
        initial.buildConfiguration = buildConfiguration ?? "Debug"
        #else
        initial.buildConfiguration = buildConfiguration ?? "Release"
        #endif
        self.summary = initial

        appendEvent(
            "runStarted",
            message: "自动拾取诊断会话已创建",
            sourceFile: AutoRegionDiagnosticsFormatting.sourceFileName(),
            fields: ["directory": directory.path]
        )
        printConsole("自动拾取诊断会话已创建，目录：\(directory.path)")
    }

    public var elapsedMs: Double {
        (CFAbsoluteTimeGetCurrent() - monotonicStart) * 1000
    }

    // MARK: Mutators

    public func updateInput(_ mutate: (inout AutoRegionInputDiagnostics) -> Void) {
        queue.sync {
            guard !finished else { return }
            mutate(&summary.input)
        }
    }

    public func updateAnalysis(_ mutate: (inout AutoRegionAnalysisDiagnostics) -> Void) {
        queue.sync {
            guard !finished else { return }
            mutate(&summary.analysis)
        }
    }

    public func updatePicker(_ mutate: (inout AutoRegionPickerDiagnostics) -> Void) {
        queue.sync {
            guard !finished else { return }
            mutate(&summary.picker)
        }
    }

    public func updatePresentation(_ mutate: (inout AutoRegionPresentationDiagnostics) -> Void) {
        queue.sync {
            guard !finished else { return }
            mutate(&summary.presentation)
        }
    }

    public func updateInteraction(_ mutate: (inout AutoRegionInteractionDiagnostics) -> Void) {
        queue.sync {
            guard !finished else { return }
            mutate(&summary.interaction)
        }
    }

    public func setAnalysisOutcome(_ outcome: AutoRegionAnalysisOutcome) {
        queue.sync {
            guard !finished else { return }
            summary.analysisOutcome = outcome
        }
    }

    public func setInteractionOutcome(_ outcome: AutoRegionInteractionOutcome) {
        queue.sync {
            guard !finished else { return }
            summary.interactionOutcome = outcome
        }
    }

    public func recordError(_ error: AutoRegionDiagError) {
        queue.sync {
            guard !finished else { return }
            summary.errors.append(error)
        }
    }

    public func setAnalysisInputImage(_ image: CGImage) {
        queue.sync {
            guard !finished else { return }
            analysisInputImage = image
        }
    }

    public func setDecisionOverlayModel(_ model: AutoRegionDecisionOverlayModel) {
        queue.sync {
            guard !finished else { return }
            decisionModel = model
        }
    }

    public func setOutcomeOverlayModel(_ model: AutoRegionOutcomeOverlayModel) {
        queue.sync {
            guard !finished else { return }
            outcomeModel = model
        }
    }

    /// 保存与上传/复制/下载相同的最终截图 PNG，供 `30-final-result.png` 落盘。
    public func setFinalResultPNGData(_ data: Data) {
        queue.sync {
            guard !finished else { return }
            finalResultPNGData = data
        }
    }

    public func applyEnginePackage(_ package: AutoRegionEnginePackage) {
        let applied: Bool = queue.sync {
            guard !finished else { return false }
            summary.analysis = package.analysis
            summary.picker = package.picker
            if package.candidates.isEmpty {
                if summary.analysisOutcome == nil {
                    summary.analysisOutcome = .noCandidates
                }
            } else {
                summary.analysisOutcome = .candidatesProduced
            }
            return true
        }
        guard applied else { return }
        appendEvent(
            "pickerCompleted",
            message: "候选计算完成，共生成 \(package.candidates.count) 个候选",
            sourceFile: "AutoRegionPicker.swift",
            fields: ["count": "\(package.candidates.count)"]
        )
    }

    @discardableResult
    public func appendEvent(
        _ event: String,
        message: String,
        sourceFile: String = AutoRegionDiagnosticsFormatting.sourceFileName(),
        fields: [String: String]? = nil,
        date: Date = Date()
    ) -> AutoRegionDiagEvent {
        let (payload, accepted) = makeEvent(
            event,
            message: message,
            sourceFile: sourceFile,
            fields: fields,
            date: date
        )
        guard accepted else { return payload }
        printConsole(message, sourceFile: sourceFile, date: date)
        queue.async { [weak self] in
            self?.appendEventLine(payload)
        }
        return payload
    }

    private func makeEvent(
        _ event: String,
        message: String,
        sourceFile: String,
        fields: [String: String]?,
        date: Date
    ) -> (AutoRegionDiagEvent, Bool) {
        queue.sync {
            let accepted = !finished
            if accepted {
                sequence += 1
            }
            return (AutoRegionDiagEvent(
                runID: runID,
                sequence: sequence,
                timestamp: AutoRegionDiagnosticsFormatting.iso8601LocalTimestamp(from: date),
                elapsedMs: (CFAbsoluteTimeGetCurrent() - monotonicStart) * 1000,
                sourceFile: sourceFile,
                event: event,
                message: message,
                fields: fields
            ), accepted)
        }
    }

    /// 已在诊断串行队列内时使用，避免 `queue.sync` 重入死锁。
    private func appendEventOnQueue(
        _ event: String,
        message: String,
        sourceFile: String,
        fields: [String: String]? = nil,
        date: Date = Date()
    ) {
        sequence += 1
        let payload = AutoRegionDiagEvent(
            runID: runID,
            sequence: sequence,
            timestamp: AutoRegionDiagnosticsFormatting.iso8601LocalTimestamp(from: date),
            elapsedMs: (CFAbsoluteTimeGetCurrent() - monotonicStart) * 1000,
            sourceFile: sourceFile,
            event: event,
            message: message,
            fields: fields
        )
        printConsole(message, sourceFile: sourceFile, date: date)
        appendEventLine(payload)
    }

    public func saveAnalysisInputPNG(_ image: CGImage) {
        setAnalysisInputImage(image)
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.finished else { return }
            do {
                try Self.writePNG(image, to: self.directory.appendingPathComponent("00-analysis-input.png"))
                self.summary.artifacts.analysisInput = "00-analysis-input.png"
                self.appendEventOnQueue(
                    "analysisInputSaved",
                    message: "已保存分析输入图",
                    sourceFile: "CaptureWindowController.swift"
                )
            } catch {
                self.appendEventOnQueue(
                    "diagnosticsWriteFailed",
                    message: "保存分析输入图失败",
                    sourceFile: "AutoRegionDiagnostics.swift"
                )
            }
        }
    }

    /// 结束会话：写 summary、叠图、HTML，清理旧目录并重建列表页。
    public func finish(
        analysisOutcome: AutoRegionAnalysisOutcome? = nil,
        interactionOutcome: AutoRegionInteractionOutcome? = nil
    ) {
        let shouldRun: Bool = queue.sync {
            guard !finished else { return false }
            finished = true
            if let analysisOutcome { summary.analysisOutcome = analysisOutcome }
            if let interactionOutcome { summary.interactionOutcome = interactionOutcome }
            if summary.interactionOutcome == nil {
                summary.interactionOutcome = .noFurtherAction
            }
            summary.finishedAt = AutoRegionDiagnosticsFormatting.iso8601LocalTimestamp()
            summary.durationMs = (CFAbsoluteTimeGetCurrent() - monotonicStart) * 1000
            return true
        }
        guard shouldRun else { return }

        // 必须强引用 self：Controller 常在 finish() 后立刻清空 session 引用；
        // 若用 [weak self]，异步写盘尚未执行就会释放，导致永远没有 report.html / index.html。
        queue.async {
            do {
                let indexURL = self.directory
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("index.html")
                let reportURL = self.directory.appendingPathComponent("report.html")
                self.appendEventOnQueue(
                    "runFinished",
                    message: "自动拾取诊断会话已完成",
                    sourceFile: "AutoRegionDiagnostics.swift",
                    fields: [
                        "report": reportURL.path,
                        "index": indexURL.path
                    ]
                )
                try self.writeArtifactsAndHTMLOnQueue()
                try Self.pruneRecent(keeping: self.directory, baseDirectory: self.directory
                    .deletingLastPathComponent()
                    .deletingLastPathComponent())
                try Self.regenerateIndexHTML(baseDirectory: self.directory
                    .deletingLastPathComponent()
                    .deletingLastPathComponent())
                self.printConsole("诊断详情页：\(reportURL.path)")
                self.printConsole("诊断列表页：\(indexURL.path)")
            } catch {
                self.appendEventOnQueue(
                    "diagnosticsWriteFailed",
                    message: "完成诊断会话写入失败",
                    sourceFile: "AutoRegionDiagnostics.swift"
                )
            }
        }
    }

    // MARK: - Private IO

    private func appendEventLine(_ event: AutoRegionDiagEvent) {
        recordedEvents.append(event)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var data = try encoder.encode(event)
            data.append(0x0A)
            let url = directory.appendingPathComponent("events.jsonl")
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            printConsole("追加事件日志失败", sourceFile: "AutoRegionDiagnostics.swift")
        }
    }

    private func encodedEventsJSONL() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return recordedEvents.compactMap {
            (try? encoder.encode($0)).flatMap { String(data: $0, encoding: .utf8) }
        }.joined(separator: "\n")
    }

    /// 必须在诊断串行队列内调用。
    private func writeArtifactsAndHTMLOnQueue() throws {
        let summaryCopy = summary
        let inputImage = analysisInputImage
        let decision = decisionModel
        let outcome = outcomeModel
        let finalPNG = finalResultPNGData

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let summaryData = try encoder.encode(summaryCopy)
        try summaryData.write(to: directory.appendingPathComponent("summary.json"), options: .atomic)

        var artifacts = summaryCopy.artifacts
        if let inputImage {
            if artifacts.analysisInput == nil {
                try Self.writePNG(inputImage, to: directory.appendingPathComponent("00-analysis-input.png"))
                artifacts.analysisInput = "00-analysis-input.png"
            }
            let decisionResult = try Self.renderOverlay(
                base: inputImage,
                draw: { context, scale in
                    Self.drawDecisionOverlay(context: context, scale: scale, model: decision)
                }
            )
            try Self.writePNG(decisionResult.image, to: directory.appendingPathComponent("10-decision-overlay.png"))
            artifacts.decisionOverlay = "10-decision-overlay.png"
            artifacts.decisionOverlayScale = Double(decisionResult.scale)

            // 候选一旦展示，会话结束时都写出最终叠图（含确认、调整、手动回退、取消），
            // 便于对照引擎候选与用户最终选区；无最终选区时仍绘制 presented/engine 矩形。
            let needsOutcome =
                summaryCopy.presentation.presented
                || summaryCopy.interaction.confirmationSource != nil
                || summaryCopy.interaction.finalSelectionRect != nil
                || summaryCopy.interaction.switchedToManual
                || summaryCopy.interaction.cancelled
                || summaryCopy.interaction.captureDispatched
                || summaryCopy.interactionOutcome == .cancelled
            if needsOutcome {
                let outcomeResult = try Self.renderOverlay(
                    base: inputImage,
                    draw: { context, scale in
                        Self.drawOutcomeOverlay(context: context, scale: scale, model: outcome)
                    }
                )
                try Self.writePNG(outcomeResult.image, to: directory.appendingPathComponent("20-outcome-overlay.png"))
                artifacts.outcomeOverlay = "20-outcome-overlay.png"
                artifacts.outcomeOverlayScale = Double(outcomeResult.scale)
            }
        }

        if let finalPNG, !finalPNG.isEmpty {
            try finalPNG.write(
                to: directory.appendingPathComponent("30-final-result.png"),
                options: .atomic
            )
            artifacts.finalResult = "30-final-result.png"
        }

        artifacts.reportHTML = "report.html"
        var finalSummary = summaryCopy
        finalSummary.artifacts = artifacts
        let finalData = try encoder.encode(finalSummary)
        try finalData.write(to: directory.appendingPathComponent("summary.json"), options: .atomic)
        summary = finalSummary

        let report = Self.renderReportHTML(summary: finalSummary, eventsJSONL: encodedEventsJSONL())
        try Self.atomicWriteUTF8(report, to: directory.appendingPathComponent("report.html"))
    }

    private func handleWriteFailure(_ message: String) {
        // 可能已在诊断队列内；用 async 避免 sync 重入。
        queue.async { [weak self] in
            self?.appendEventOnQueue(
                "diagnosticsWriteFailed",
                message: message,
                sourceFile: "AutoRegionDiagnostics.swift"
            )
        }
    }

    private func printConsole(
        _ message: String,
        sourceFile: String = AutoRegionDiagnosticsFormatting.sourceFileName(),
        date: Date = Date()
    ) {
        let stamp = AutoRegionDiagnosticsFormatting.consoleTimestamp(from: date)
        print("[\(stamp)] [\(sourceFile)] \(message)")
    }

    // MARK: - Static helpers

    public static func uniqueDirectory(named name: String, inside parent: URL) throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    public static func pruneRecent(keeping current: URL?, baseDirectory: URL) throws {
        let recent = baseDirectory.appendingPathComponent("recent", isDirectory: true)
        guard FileManager.default.fileExists(atPath: recent.path) else { return }
        let dirs = try FileManager.default.contentsOfDirectory(
            at: recent,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        .filter(\.hasDirectoryPath)
        .sorted { lhs, rhs in
            let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return ld > rd
        }

        for dir in dirs.dropFirst(maxRecentSessions) {
            if let current, dir.standardizedFileURL == current.standardizedFileURL {
                continue
            }
            try? FileManager.default.removeItem(at: dir)
        }
    }

    public static func listRecentSummaries(baseDirectory: URL = defaultBaseDirectory) -> [(directory: URL, summary: AutoRegionRunSummary)] {
        let recent = baseDirectory.appendingPathComponent("recent", isDirectory: true)
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: recent,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let decoder = JSONDecoder()
        return dirs
            .filter(\.hasDirectoryPath)
            .compactMap { dir -> (URL, AutoRegionRunSummary)? in
                let url = dir.appendingPathComponent("summary.json")
                guard let data = try? Data(contentsOf: url),
                      let summary = try? decoder.decode(AutoRegionRunSummary.self, from: data) else {
                    return nil
                }
                return (dir, summary)
            }
            .sorted { lhs, rhs in
                lhs.1.startedAt > rhs.1.startedAt
            }
    }

    public static func regenerateIndexHTML(baseDirectory: URL = defaultBaseDirectory) throws {
        let items = listRecentSummaries(baseDirectory: baseDirectory)
        let html = renderIndexHTML(items: items)
        try atomicWriteUTF8(html, to: baseDirectory.appendingPathComponent("index.html"))
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        guard let dest else {
            throw NSError(domain: "AutoRegionDiagnostics", code: 1, userInfo: nil)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "AutoRegionDiagnostics", code: 2, userInfo: nil)
        }
    }

    public static func atomicWriteUTF8(_ string: String, to url: URL) throws {
        let temp = url.appendingPathExtension("tmp")
        try string.write(to: temp, atomically: true, encoding: .utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: temp, to: url)
    }

    public static func renderOverlay(
        base: CGImage,
        maxDimension: CGFloat = overlayMaxDimension,
        draw: (CGContext, CGFloat) -> Void
    ) throws -> (image: CGImage, scale: CGFloat) {
        let largest = CGFloat(max(base.width, base.height))
        let scale = largest > maxDimension ? maxDimension / largest : 1
        let width = max(1, Int(CGFloat(base.width) * scale))
        let height = max(1, Int(CGFloat(base.height) * scale))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: base.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "AutoRegionDiagnostics", code: 3, userInfo: nil)
        }
        context.interpolationQuality = .medium
        context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
        // 模型矩形使用原图像素坐标；绘制器用该比例映射到诊断预览图。
        draw(context, scale)
        guard let image = context.makeImage() else {
            throw NSError(domain: "AutoRegionDiagnostics", code: 4, userInfo: nil)
        }
        return (image, scale)
    }

    /// 将分析局部逻辑矩形（原点左下）映射到叠图像素（原点左上）。
    public static func analysisRectToOverlayPixels(
        _ rect: CGRect,
        analysisLogicalSize: CGSize,
        imagePixelSize: CGSize,
        overlayScale: CGFloat
    ) -> CGRect {
        let sx = imagePixelSize.width / max(analysisLogicalSize.width, 1) * overlayScale
        let sy = imagePixelSize.height / max(analysisLogicalSize.height, 1) * overlayScale
        let x = rect.minX * sx
        let height = rect.height * sy
        let y = (analysisLogicalSize.height - rect.maxY) * sy
        return CGRect(x: x, y: y, width: rect.width * sx, height: height)
    }

    private static func drawDecisionOverlay(
        context: CGContext,
        scale: CGFloat,
        model: AutoRegionDecisionOverlayModel
    ) {
        let colors: [(String, CGColor)] = [
            ("attention", CGColor(red: 1, green: 0.6, blue: 0.1, alpha: 0.9)),
            ("objectness", CGColor(red: 0.2, green: 0.7, blue: 1, alpha: 0.9)),
            ("rectangle", CGColor(red: 0.3, green: 0.9, blue: 0.4, alpha: 0.9)),
            ("document", CGColor(red: 0.8, green: 0.4, blue: 1, alpha: 0.9)),
            ("background", CGColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 0.7))
        ]
        let colorMap = Dictionary(uniqueKeysWithValues: colors)

        context.setLineWidth(1)
        context.setStrokeColor(CGColor(red: 0.95, green: 0.85, blue: 0.2, alpha: 0.85))
        for item in model.textBoxes {
            let rect = contextRect(item.rect, scale: scale, contextHeight: CGFloat(context.height))
            context.stroke(rect)
            drawLabel(item.id, at: rect.origin, in: context)
        }

        for cue in model.cues {
            let rect = contextRect(cue.rect, scale: scale, contextHeight: CGFloat(context.height))
            let color = colorMap[cue.kind] ?? CGColor(gray: 0.8, alpha: 0.8)
            context.setStrokeColor(color)
            context.stroke(rect)
            drawLabel(cue.id, at: rect.origin, in: context)
        }

        for proposal in model.proposals {
            let rect = contextRect(proposal.rect, scale: scale, contextHeight: CGFloat(context.height))
            let isFinal = model.finalIDs.contains(proposal.id)
            let isEligible = model.eligibleIDs.contains(proposal.id)
            let isSuppressed = model.suppressedIDs.contains(proposal.id)
            if isFinal {
                context.setStrokeColor(CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1))
                context.setLineWidth(3)
            } else if isEligible {
                context.setStrokeColor(CGColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 1))
                context.setLineWidth(2)
            } else if isSuppressed {
                context.setStrokeColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.8))
                context.setLineWidth(1)
            } else {
                context.setStrokeColor(CGColor(red: 0.2, green: 0.5, blue: 1, alpha: 0.9))
                context.setLineWidth(1.5)
            }
            context.stroke(rect)
            let scoreText = proposal.score.map { String(format: "%.2f", $0) } ?? "-"
            drawLabel("\(proposal.id)/\(proposal.path)/\(scoreText)", at: rect.origin, in: context)
        }

        drawLegend(
            colors.map { ("线索 \($0.0)", $0.1) } + [
                ("文本框", CGColor(red: 0.95, green: 0.85, blue: 0.2, alpha: 0.85)),
                ("最终候选", CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1)),
                ("可用候选", CGColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 1)),
                ("已抑制", CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.8)),
                ("其他候选", CGColor(red: 0.2, green: 0.5, blue: 1, alpha: 0.9))
            ],
            in: context
        )
    }

    private static func drawOutcomeOverlay(
        context: CGContext,
        scale: CGFloat,
        model: AutoRegionOutcomeOverlayModel
    ) {
        context.setLineWidth(2)
        context.setStrokeColor(CGColor(red: 0.2, green: 0.5, blue: 1, alpha: 1))
        for rect in model.engineCandidateRects {
            context.stroke(contextRect(rect, scale: scale, contextHeight: CGFloat(context.height)))
        }
        context.setStrokeColor(CGColor(red: 0.1, green: 0.85, blue: 0.4, alpha: 1))
        for rect in model.presentedRects {
            context.stroke(contextRect(rect, scale: scale, contextHeight: CGFloat(context.height)))
        }
        if let final = model.finalSelectionRect {
            context.setStrokeColor(CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1))
            context.setLineWidth(3)
            context.stroke(contextRect(final, scale: scale, contextHeight: CGFloat(context.height)))
        }
        if let first = model.finalSelectionRect ?? model.presentedRects.first {
            let delta = model.edgeDeltas
                .map { "\($0.key):\($0.value)" }
                .sorted()
                .joined(separator: " ")
            if !delta.isEmpty {
                let point = contextRect(
                    first,
                    scale: scale,
                    contextHeight: CGFloat(context.height)
                ).origin
                drawLabel(delta, at: CGPoint(x: point.x, y: point.y - 14), in: context)
            }
        }
    }

    private static func contextRect(
        _ rect: CGRect,
        scale: CGFloat,
        contextHeight: CGFloat
    ) -> CGRect {
        let scaled = rect.applying(CGAffineTransform(scaleX: scale, y: scale))
        return CGRect(
            x: scaled.minX,
            y: contextHeight - scaled.maxY,
            width: scaled.width,
            height: scaled.height
        )
    }

    private static func drawLegend(_ items: [(String, CGColor)], in context: CGContext) {
        let rowHeight: CGFloat = 14
        let width: CGFloat = 112
        let height = CGFloat(items.count) * rowHeight + 8
        let origin = CGPoint(x: 8, y: max(8, CGFloat(context.height) - height - 8))
        context.setFillColor(CGColor(gray: 0, alpha: 0.62))
        context.fill(CGRect(origin: origin, size: CGSize(width: width, height: height)))
        for (index, item) in items.enumerated() {
            let y = origin.y + 4 + CGFloat(index) * rowHeight
            context.setFillColor(item.1)
            context.fill(CGRect(x: origin.x + 4, y: y + 3, width: 8, height: 8))
            drawLabel(item.0, at: CGPoint(x: origin.x + 14, y: y), in: context)
        }
    }

    private static func drawLabel(_ text: String, at point: CGPoint, in context: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let string = NSAttributedString(string: text, attributes: attrs)
        let size = string.size()
        let rect = CGRect(x: point.x, y: point.y, width: size.width + 4, height: size.height + 2)
        context.setFillColor(CGColor(gray: 0, alpha: 0.55))
        context.fill(rect)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        string.draw(at: CGPoint(x: point.x + 2, y: point.y + 1))
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - HTML

    public static func renderIndexHTML(items: [(directory: URL, summary: AutoRegionRunSummary)]) -> String {
        let rows = items.map { item -> String in
            let summary = item.summary
            let dirName = item.directory.lastPathComponent
            let shortID = String(summary.runID.replacingOccurrences(of: "-", with: "").prefix(8))
            let duration = summary.durationMs.map { String(format: "%.0f ms", $0) } ?? "-"
            let count = summary.presentation.engineResultCount
            let files = ([summary.analysis.sourceFiles.first, summary.picker.sourceFile, summary.presentation.sourceFile]
                .compactMap { $0 }
                .prefix(3))
                .joined(separator: ", ")
            return """
            <tr>
              <td>\(escape(summary.startedAt))</td>
              <td><code>\(escape(shortID))</code></td>
              <td>\(escape(AutoRegionDiagnosticsFormatting.chineseAnalysisOutcome(summary.analysisOutcome)))</td>
              <td>\(escape(AutoRegionDiagnosticsFormatting.chineseInteractionOutcome(summary.interactionOutcome)))</td>
              <td>\(escape(duration))</td>
              <td>\(count)</td>
              <td>\(escape(files))</td>
              <td><a href="recent/\(escape(dirName))/report.html">查看本次详情</a></td>
            </tr>
            """
        }.joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8"/>
          <title>自动拾取诊断列表</title>
          <style>
            body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;margin:24px;color:#1a1a1a;background:#f7f7f5}
            h1{font-size:22px;margin:0 0 16px}
            table{border-collapse:collapse;width:100%;background:#fff}
            th,td{border:1px solid #ddd;padding:8px 10px;font-size:13px;text-align:left}
            th{background:#efefea}
            code{font-size:12px}
            a{color:#0b57d0}
          </style>
        </head>
        <body>
          <h1>自动拾取诊断（最近 \(items.count) 次）</h1>
          <table>
            <thead>
              <tr>
                <th>开始时间</th><th>runID</th><th>算法结果</th><th>交互结果</th>
                <th>耗时</th><th>候选数</th><th>主要文件</th><th>详情</th>
              </tr>
            </thead>
            <tbody>
            \(rows.isEmpty ? "<tr><td colspan=\"8\">暂无会话</td></tr>" : rows)
            </tbody>
          </table>
        </body>
        </html>
        """
    }

    public static func renderReportHTML(summary: AutoRegionRunSummary, eventsJSONL: String) -> String {
        let events = parseEvents(eventsJSONL)
        let timeline = events.map { event in
            """
            <tr>
              <td>\(escape(event.timestamp))</td>
              <td>\(String(format: "%.1f", event.elapsedMs))</td>
              <td>\(escape(event.sourceFile))</td>
              <td>\(escape(event.event))</td>
              <td>\(escape(event.message))</td>
            </tr>
            """
        }.joined(separator: "\n")

        func imageBlock(_ name: String?, label: String) -> String {
            guard let name else {
                return "<p class=\"missing\">\(escape(label))：本次未生成该图片</p>"
            }
            return """
            <figure>
              <figcaption>\(escape(label))</figcaption>
              <img src="\(escape(name))" alt="\(escape(label))"/>
            </figure>
            """
        }

        let duration = summary.durationMs.map { String(format: "%.1f ms", $0) } ?? "-"
        let input = summary.input
        let shortID = String(summary.runID.replacingOccurrences(of: "-", with: "").prefix(8))
        let pickerStageSummary = renderPickerStageSummary(summary.picker)
        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8"/>
          <title>自动拾取诊断 \(escape(shortID))</title>
          <style>
            :root{
              --bg:#f4f4f1;--card:#fff;--line:#e2e2dc;--text:#1a1a1a;--muted:#666;
              --accent:#0b57d0;--tab:#efefea;--tab-active:#fff;
            }
            *{box-sizing:border-box}
            body{
              font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;
              margin:0;color:var(--text);background:var(--bg);line-height:1.45;
            }
            .page{max-width:1100px;margin:0 auto;padding:20px 20px 40px}
            .header{
              background:var(--card);border:1px solid var(--line);border-radius:10px;
              padding:16px 18px;margin-bottom:14px;
            }
            .header-top{display:flex;flex-wrap:wrap;align-items:baseline;gap:10px 16px;margin-bottom:10px}
            h1{font-size:20px;margin:0}
            .back{color:var(--accent);text-decoration:none;font-size:13px}
            .back:hover{text-decoration:underline}
            .meta-grid{
              display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));
              gap:6px 18px;font-size:13px;
            }
            .meta-grid span{color:var(--muted)}
            code{font-size:12px;background:#f0f0ea;padding:1px 5px;border-radius:4px}
            .tabs{background:var(--card);border:1px solid var(--line);border-radius:10px;overflow:hidden}
            .tab-controls{display:none}
            .tab-nav{
              display:flex;flex-wrap:wrap;gap:0;border-bottom:1px solid var(--line);background:var(--tab);
            }
            .tab-nav label{
              padding:11px 16px;font-size:13px;cursor:pointer;color:#444;
              border-right:1px solid var(--line);user-select:none;
            }
            .tab-nav label:hover{background:#e8e8e2}
            .tab-panels{padding:16px 18px;min-height:280px}
            .tab-panel{display:none}
            .tab-panel h2{font-size:15px;margin:0 0 12px}
            .kv{display:grid;grid-template-columns:140px 1fr;gap:6px 12px;font-size:13px;max-width:720px}
            .kv dt{color:var(--muted)}
            .kv dd{margin:0}
            table{border-collapse:collapse;width:100%}
            th,td{border:1px solid #ddd;padding:6px 8px;font-size:12px;text-align:left;vertical-align:top}
            th{background:#efefea}
            details{margin:8px 0;border:1px solid var(--line);border-radius:6px;padding:8px 10px;background:#fafaf7}
            summary{cursor:pointer;font-weight:600;font-size:13px}
            pre{
              margin:8px 0 0;padding:10px;background:#1e1e1e;color:#e8e8e8;
              border-radius:6px;overflow:auto;font-size:11px;line-height:1.4;max-height:60vh;
            }
            figure{margin:0 0 16px}
            figcaption{font-size:13px;font-weight:600;margin-bottom:6px}
            img{max-width:100%;border:1px solid #ccc;border-radius:4px;background:#fff}
            .missing{color:var(--muted);font-size:13px}
            .files{margin:0;padding-left:18px;font-size:13px}
            .files li{margin:6px 0}
            a{color:var(--accent)}
            #tab-overview:checked ~ .tab-nav label[for="tab-overview"],
            #tab-artifacts:checked ~ .tab-nav label[for="tab-artifacts"],
            #tab-timeline:checked ~ .tab-nav label[for="tab-timeline"],
            #tab-stages:checked ~ .tab-nav label[for="tab-stages"],
            #tab-files:checked ~ .tab-nav label[for="tab-files"]{
              background:var(--tab-active);color:var(--text);font-weight:600;
              box-shadow:inset 0 -2px 0 var(--accent);
            }
            #tab-overview:checked ~ .tab-panels #panel-overview,
            #tab-artifacts:checked ~ .tab-panels #panel-artifacts,
            #tab-timeline:checked ~ .tab-panels #panel-timeline,
            #tab-stages:checked ~ .tab-panels #panel-stages,
            #tab-files:checked ~ .tab-panels #panel-files{display:block}
          </style>
        </head>
        <body>
          <div class="page">
            <header class="header">
              <div class="header-top">
                <h1>自动拾取诊断详情</h1>
                <a class="back" href="../../index.html">返回列表</a>
              </div>
              <div class="meta-grid">
                <div><span>开始</span> \(escape(summary.startedAt))</div>
                <div><span>结束</span> \(escape(summary.finishedAt ?? "-"))</div>
                <div><span>runID</span> <code>\(escape(shortID))</code></div>
                <div><span>耗时</span> \(escape(duration))</div>
                <div><span>算法</span> \(escape(AutoRegionDiagnosticsFormatting.chineseAnalysisOutcome(summary.analysisOutcome)))</div>
                <div><span>交互</span> \(escape(AutoRegionDiagnosticsFormatting.chineseInteractionOutcome(summary.interactionOutcome)))</div>
              </div>
            </header>

            <div class="tabs">
              <input class="tab-controls" type="radio" name="diag-tab" id="tab-overview" checked/>
              <input class="tab-controls" type="radio" name="diag-tab" id="tab-artifacts"/>
              <input class="tab-controls" type="radio" name="diag-tab" id="tab-timeline"/>
              <input class="tab-controls" type="radio" name="diag-tab" id="tab-stages"/>
              <input class="tab-controls" type="radio" name="diag-tab" id="tab-files"/>
              <nav class="tab-nav">
                <label for="tab-overview">概览</label>
                <label for="tab-artifacts">中间产物</label>
                <label for="tab-timeline">时间线</label>
                <label for="tab-stages">阶段详情</label>
                <label for="tab-files">原始文件</label>
              </nav>
              <div class="tab-panels">
                <section class="tab-panel" id="panel-overview">
                  <h2>输入信息</h2>
                  <dl class="kv">
                    <dt>显示器 ID</dt><dd>\(input.targetDisplayID.map(String.init) ?? "-")</dd>
                    <dt>倍率</dt><dd>\(input.backingScaleFactor.map { String(format: "%.2f", $0) } ?? "-")</dd>
                    <dt>分析逻辑尺寸</dt><dd>\(sizeText(input.analysisTargetSize))</dd>
                    <dt>分析物理像素</dt><dd>\(sizeText(input.analysisImagePixelSize))</dd>
                    <dt>源窗口矩形</dt><dd>\(rectText(input.sourceWindowRectInScreen))</dd>
                    <dt>来源 Bundle</dt><dd>\(escape(input.sourceBundleIdentifier ?? "-"))</dd>
                    <dt>完整 runID</dt><dd><code>\(escape(summary.runID))</code></dd>
                  </dl>
                </section>
                <section class="tab-panel" id="panel-artifacts">
                  <h2>中间产物</h2>
                  \(imageBlock(summary.artifacts.finalResult, label: "最终截图（真实结果）"))
                  \(imageBlock(summary.artifacts.analysisInput, label: "分析输入图"))
                  \(imageBlock(summary.artifacts.decisionOverlay, label: "决策叠图"))
                  \(imageBlock(summary.artifacts.outcomeOverlay, label: "结果叠图（边界标注，非最终截图）"))
                </section>
                <section class="tab-panel" id="panel-timeline">
                  <h2>中文时间线</h2>
                  <table>
                    <thead><tr><th>时间</th><th>耗时 ms</th><th>文件</th><th>事件</th><th>说明</th></tr></thead>
                    <tbody>\(timeline.isEmpty ? "<tr><td colspan=\"5\">无事件</td></tr>" : timeline)</tbody>
                  </table>
                </section>
                <section class="tab-panel" id="panel-stages">
                  <h2>阶段详情</h2>
                  <details open><summary>OCR</summary><pre>\(escape(prettyJSON(summary.analysis.ocr)))</pre></details>
                  <details><summary>视觉分析</summary><pre>\(escape(prettyJSON(summary.analysis)))</pre></details>
                  <details open><summary>Picker 中文摘要</summary>\(pickerStageSummary)</details>
                  <details><summary>Picker 原始数据</summary><pre>\(escape(prettyJSON(summary.picker)))</pre></details>
                  <details><summary>展示</summary><pre>\(escape(prettyJSON(summary.presentation)))</pre></details>
                  <details><summary>用户操作</summary><pre>\(escape(prettyJSON(summary.interaction)))</pre></details>
                </section>
                <section class="tab-panel" id="panel-files">
                  <h2>原始文件</h2>
                  <ul class="files">
                    <li><a href="summary.json">summary.json</a></li>
                    <li><a href="events.jsonl">events.jsonl</a></li>
                    \(summary.artifacts.finalResult.map { "<li><a href=\"\($0)\">\($0)</a></li>" } ?? "")
                    \(summary.artifacts.analysisInput.map { "<li><a href=\"\($0)\">\($0)</a></li>" } ?? "")
                    \(summary.artifacts.decisionOverlay.map { "<li><a href=\"\($0)\">\($0)</a></li>" } ?? "")
                    \(summary.artifacts.outcomeOverlay.map { "<li><a href=\"\($0)\">\($0)</a></li>" } ?? "")
                  </ul>
                </section>
              </div>
            </div>
          </div>
        </body>
        </html>
        """
    }

    private static func escape(_ value: String) -> String {
        AutoRegionDiagnosticsFormatting.escapeHTML(value)
    }

    private static func sizeText(_ size: AutoRegionDiagSize?) -> String {
        guard let size else { return "-" }
        return String(format: "%.1f × %.1f", size.width, size.height)
    }

    private static func rectText(_ rect: AutoRegionDiagRect?) -> String {
        guard let rect else { return "-" }
        return String(format: "x=%.1f y=%.1f w=%.1f h=%.1f", rect.x, rect.y, rect.width, rect.height)
    }

    private static func prettyJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    private static func renderPickerStageSummary(_ picker: AutoRegionPickerDiagnostics) -> String {
        let rows = picker.proposalStages.map { item in
            """
            <tr>
              <td>\(escape(item.proposalID))</td>
              <td>\(escape(chinesePickerStage(item.stage)))</td>
              <td>\(escape(chinesePickerStatus(item.status)))</td>
              <td>\(escape(item.reason.map(chinesePickerReason) ?? "-"))</td>
              <td>\(escape(rectText(item.rect)))</td>
            </tr>
            """
        }.joined(separator: "\n")
        let selectedPath = picker.selectedPath.map { chinesePickerReason($0.rawValue) } ?? "-"
        let selectionReason = picker.pathSelectionReason.map { chinesePickerReason($0.rawValue) } ?? "-"
        let entryReject = picker.entryRejectReason.map(chinesePickerReason) ?? "无"
        return """
        <dl class="kv">
          <dt>入口拒绝原因</dt><dd>\(escape(entryReject))</dd>
          <dt>选中路径</dt><dd>\(escape(selectedPath))</dd>
          <dt>路径选择原因</dt><dd>\(escape(selectionReason))</dd>
        </dl>
        <table>
          <thead><tr><th>候选</th><th>阶段</th><th>状态</th><th>原因</th><th>矩形</th></tr></thead>
          <tbody>\(rows.isEmpty ? "<tr><td colspan=\"5\">无候选阶段记录</td></tr>" : rows)</tbody>
        </table>
        """
    }

    private static func chinesePickerStage(_ value: String) -> String {
        switch value {
        case "rawProposal": return "原始提议"
        case "visuallyValidated": return "视觉校正"
        case "tightened": return "空白尾收紧"
        case "eligible": return "资格过滤"
        case "representative": return "主体代表筛选"
        case "suppressed": return "冲突抑制"
        case "final": return "最终候选"
        default: return value
        }
    }

    private static func chinesePickerStatus(_ value: String) -> String {
        switch value {
        case "kept": return "保留"
        case "dropped": return "丢弃"
        default: return value
        }
    }

    private static func chinesePickerReason(_ value: String) -> String {
        switch value {
        case "insufficientTextAndNoDocumentCue": return "文本框不足且没有文档线索"
        case "anchorBand": return "锚点带路径"
        case "rectangle": return "矩形路径"
        case "objectness": return "物体性路径"
        case "attentionText": return "显著性文本路径"
        case "ocrFallback": return "OCR 几何回退"
        case "skippedForVisionPrimary": return "视觉主路径无需收紧"
        case "trimmed": return "已裁去空白尾部"
        case "blankTailRejected": return "空白尾部检查未通过"
        case "ineligible": return "不满足候选资格"
        case "sharedMajorForeground": return "与代表候选共享主要前景"
        case "top1ProductContract": return "Top-1 产品约束"
        case "rectanglePreferredOverShortAnchor": return "矩形优先于短锚点带"
        case "anchorAvailable": return "锚点带可用"
        case "rectangleAvailable": return "矩形可用"
        case "objectnessAvailable": return "物体性线索可用"
        case "attentionAvailable": return "显著性线索可用"
        case "allVisualPathsEmpty": return "视觉路径均无结果"
        case "visualPathIneligibleFallbackToOCR": return "视觉路径不合格，回退 OCR"
        default: return value
        }
    }

    private static func parseEvents(_ jsonl: String) -> [AutoRegionDiagEvent] {
        let decoder = JSONDecoder()
        let trimmed = jsonl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else { return [] }

        // 兼容曾经误写成 JSON 数组的历史诊断文件。
        if let array = try? decoder.decode([AutoRegionDiagEvent].self, from: data) {
            return array
        }

        // 当前格式：一行一个压缩 JSON 对象；不完整的最后一行忽略。
        return trimmed
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line in
                guard let lineData = line.data(using: .utf8) else { return nil }
                return try? decoder.decode(AutoRegionDiagEvent.self, from: lineData)
            }
    }
}

// MARK: - Overlay model builder

public enum AutoRegionOverlayBuilder {
    public static func decisionModel(
        from analysis: AutoRegionAnalysisDiagnostics,
        picker: AutoRegionPickerDiagnostics,
        analysisLogicalSize: CGSize,
        imagePixelSize: CGSize,
        overlayScale: CGFloat = 1
    ) -> AutoRegionDecisionOverlayModel {
        func map(_ rect: AutoRegionDiagRect) -> CGRect {
            AutoRegionDiagnosticsSession.analysisRectToOverlayPixels(
                rect.cgRect,
                analysisLogicalSize: analysisLogicalSize,
                imagePixelSize: imagePixelSize,
                overlayScale: overlayScale
            )
        }

        var model = AutoRegionDecisionOverlayModel()
        model.textBoxes = analysis.ocr.boxes.map { ($0.boxID, map($0.rect)) }
        model.cues = (analysis.visualCues ?? []).enumerated().map { index, cue in
            (
                id: "V\(index + 1)",
                kind: cue.kind,
                rect: map(cue.rect)
            )
        }
        for proposal in picker.paths.flatMap(\.proposals) {
            model.proposals.append(
                (
                    id: proposal.proposalID,
                    path: proposal.path.rawValue,
                    rect: map(proposal.rect),
                    score: proposal.rankingScore ?? proposal.confidence
                )
            )
        }
        for stage in picker.proposalStages {
            switch stage.stage {
            case "eligible" where stage.status == "kept":
                model.eligibleIDs.insert(stage.proposalID)
            case "suppressed" where stage.status == "dropped":
                model.suppressedIDs.insert(stage.proposalID)
            case "final" where stage.status == "kept":
                model.finalIDs.insert(stage.proposalID)
            default:
                break
            }
        }
        for final in picker.finalCandidates {
            model.finalIDs.insert(final.proposalID)
            model.proposals.append(
                (
                    id: final.proposalID,
                    path: final.path.rawValue,
                    rect: map(final.rect),
                    score: final.rankingScore ?? final.confidence
                )
            )
        }
        return model
    }

    public static func outcomeModel(
        engineLocalRects: [CGRect],
        presentedAnalysisLocalRects: [CGRect],
        finalAnalysisLocalRect: CGRect?,
        edgeDeltas: [String: Double],
        analysisLogicalSize: CGSize,
        imagePixelSize: CGSize,
        overlayScale: CGFloat = 1
    ) -> AutoRegionOutcomeOverlayModel {
        func map(_ rect: CGRect) -> CGRect {
            AutoRegionDiagnosticsSession.analysisRectToOverlayPixels(
                rect,
                analysisLogicalSize: analysisLogicalSize,
                imagePixelSize: imagePixelSize,
                overlayScale: overlayScale
            )
        }
        return AutoRegionOutcomeOverlayModel(
            engineCandidateRects: engineLocalRects.map(map),
            presentedRects: presentedAnalysisLocalRects.map(map),
            finalSelectionRect: finalAnalysisLocalRect.map(map),
            edgeDeltas: edgeDeltas
        )
    }
}
