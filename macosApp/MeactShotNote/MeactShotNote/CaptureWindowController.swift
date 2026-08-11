import Cocoa
import StitcherKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// 跨异步回调共享的自动拾取完成标记，避免 `inout Bool` 无法逃逸捕获。
private final class AutoRegionPickFinishFlag: @unchecked Sendable {
    var value = false
}

/// 只负责绘制 SwiftUI 浮层并主动放弃命中，让底层 `CaptureView` 统一接收选区鼠标事件。
class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    /// 始终返回 `nil`，让视觉浮层不截获底层选区视图的鼠标事件。
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
}

/// 截屏遮罩的 AppKit 事件入口；把鼠标生命周期转交控制器，并让 SwiftUI 只承担显示。
class CaptureView: NSView {
    weak var controller: CaptureWindowController?
    private var overlayHostingView: PassthroughHostingView<SelectionOverlayView>?
    private var magnifierHostingView: PassthroughHostingView<MagnifierView>?

    override var acceptsFirstResponder: Bool { true }

    /// 将按下事件交给会话控制器决定新建、移动或缩放选区。
    override func mouseDown(with event: NSEvent) {
        controller?.handleMouseDown(event)
    }

    /// 转发拖拽事件，保持所有选区状态只由控制器维护。
    override func mouseDragged(with event: NSEvent) {
        controller?.handleMouseDragged(event)
    }

    /// 转发抬起事件以结束选区拖拽或显示工具栏。
    override func mouseUp(with event: NSEvent) {
        controller?.handleMouseUp(event)
    }

    /// 转发移动事件，用于放大镜和调整手柄光标更新。
    override func mouseMoved(with event: NSEvent) {
        controller?.handleMouseMoved(event)
    }

    /// 将键盘确认、取消和候选快捷键统一交给控制器处理。
    override func keyDown(with event: NSEvent) {
        controller?.handleKeyDown(event)
    }

    /// 保留视图级滚轮入口；长截屏实际采集由全局事件监听处理。
    override func scrollWheel(with event: NSEvent) {
        controller?.handleScrollWheel(event)
    }

    /// 更新透明 SwiftUI 遮罩内容，并保持其 frame 与 AppKit 内容视图同步。
    func updateOverlay(with view: SelectionOverlayView) {
        if let overlayHostingView {
            overlayHostingView.rootView = view
            return
        }

        let hostingView = PassthroughHostingView(rootView: view)
        hostingView.frame = bounds
        hostingView.autoresizingMask = [.width, .height]
        addSubview(hostingView)
        overlayHostingView = hostingView
    }

    /// 独立创建、移动或移除放大镜层，避免主遮罩随鼠标高频重绘。
    func updateMagnifier(image: NSImage?, at point: CGPoint) {
        guard let image else {
            magnifierHostingView?.isHidden = true
            return
        }

        let hostingView: PassthroughHostingView<MagnifierView>
        if let magnifierHostingView {
            hostingView = magnifierHostingView
            hostingView.rootView = MagnifierView(image: image)
        } else {
            hostingView = PassthroughHostingView(rootView: MagnifierView(image: image))
            addSubview(hostingView)
            magnifierHostingView = hostingView
        }

        let side = MagnifierView.layoutSize
        hostingView.frame = CGRect(
            x: point.x + 80 - side / 2,
            y: point.y - 80 - side / 2,
            width: side,
            height: side
        )
        hostingView.isHidden = false
    }
}

/// 单次截屏会话的编排器：锁定目标显示器及倍率，管理选区/窗口层级，并串联采帧、拼接、预览、诊断与上传。
class CaptureWindowController: NSWindowController, NSWindowDelegate {
    static let shared = CaptureWindowController()

    /// 默认展示模型返回的最多四个结果；旧 OCR/Vision Picker 保留为可切换的 legacy 路径。
    private enum AutoRegionDetectionMode: Sendable {
        case model
        case legacy
    }

    private static let autoRegionDetectionMode: AutoRegionDetectionMode = .model

    private enum CaptureLeaveAction: String {
        case upload
        case copy
        case download

        var diagnosticsMessage: String {
            switch self {
            case .upload: return "已派发截图上传动作"
            case .copy: return "已派发截图复制动作"
            case .download: return "已派发截图下载动作"
            }
        }
    }

    private enum ScrollCaptureTuning {
        static let commitCoalesceDelay: TimeInterval = 0.01
        static let tailCaptureSettleDelay: TimeInterval = 0.12
        static let rejectHintThreshold = 3
        static let streamFPS = 30
    }

    private var selectionRect: CGRect?
    private var startPoint: CGPoint?
    private var selectionAdjustmentSession: CaptureSelectionAdjustmentSession?
    private var currentMouseLocation: CGPoint = .zero

    private var toolbarWindow: NSPanel?
    private var toolbarOutsideClickMonitor: Any?
    private var captureView: CaptureView?
    private var screenImage: NSImage?
    private var captureSessionGate = CaptureSessionGate()
    private var sourceApplication: NSRunningApplication?
    private var recentExternalApplication: NSRunningApplication?

    private var targetScreen: NSScreen?
    private var targetDisplayID: CGDirectDisplayID?
    private let autoRegionPickTimeout: TimeInterval = 5
    private var autoRegionPickToken: UUID?
    private var isAutoRegionPicking = false
    private var autoRegionCandidates: [CGRect] = []
    /// 贯穿截屏会话的诊断 runID 上下文；与 `autoRegionPickToken` 职责分离。
    private var autoRegionDiagnosticsSession: AutoRegionDiagnosticsSession?
    private var autoRegionDiagnosticsAnalysisOffset: CGPoint = .zero
    private var autoRegionDiagnosticsAnalysisTargetSize: CGSize = .zero
    private var autoRegionDiagnosticsImagePixelSize: CGSize = .zero
    private var autoRegionDiagnosticsEngineLocalRects: [CGRect] = []
    private var autoRegionDiagnosticsPresentedScreenRects: [CGRect] = []
    private var autoRegionDiagnosticsOriginalCandidateRect: CGRect?
    private var autoRegionDiagnosticsConfirmationSource: AutoRegionConfirmationSource?
    private var autoRegionDiagnosticsDidPresentCandidates = false

    private lazy var topLeftBottomRightResizeCursor = Self.makeDiagonalResizeCursor(
        symbolName: "arrow.up.left.and.arrow.down.right"
    )
    private lazy var topRightBottomLeftResizeCursor = Self.makeDiagonalResizeCursor(
        symbolName: "arrow.up.right.and.arrow.down.left"
    )

    private var targetScreenFrame: CGRect {
        targetScreen?.frame ?? NSScreen.main?.frame ?? .zero
    }

    // 滚动截屏模式
    private var isScrollCaptureMode = false
    private var scrollFrames: [CapturedFrame] = []
    private var lastScrollTime: Date = Date()
    private var scrollEventMonitor: Any?
    private var indicatorWindow: NSWindow?
    private var previewWindow: NSWindow?

    // 几何位移追踪 / SCStream 主时间线
    private var scrollPlanner = ScrollCapturePlanner()
    private var pendingScrollCaptureWorkItem: DispatchWorkItem?
    private var isScrollCaptureInFlight = false
    private var needsFollowUpScrollCommit = false
    private var activeScrollCaptureScale: CGFloat = 1
    private let scrollStitcher = ImageStitcher()
    private let scrollStitchQueue = DispatchQueue(
        label: "dev.meact.MeactShotNote.scroll-stitch",
        qos: .userInitiated
    )
    private var scrollPreviewImage: NSImage?
    private var scrollPreviewFollowState = ScrollPreviewFollowState()
    private var scrollRejectStreak = 0
    private var scrollCaptureStatusHint: String?
    private let scrollStreamSource = ScrollCaptureStreamSource(maximumFrameRate: ScrollCaptureTuning.streamFPS)
    private let scrollFrameRing = ScrollCaptureFrameRing(capacity: 8)
    private var scrollAreaCaptureContext: ScreenCapture.AreaCaptureContext?
    private var scrollStreamFailed = false

    private var localKeyEventMonitor: Any?


    private struct ScrollCaptureProgress {
        let recordedOffset: Double?
        let consumedOffset: Double
        let frameSource: ScrollCaptureFrameSourceKind
    }

    private init() {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .screenSaver
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        super.init(window: window)
        window.delegate = self

        setupCaptureView()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 安装负责事件的 `CaptureView`，使窗口内容层与 SwiftUI 视觉浮层职责分离。
    private func setupCaptureView() {
        let view = CaptureView(frame: .zero)
        view.autoresizingMask = [.width, .height]
        view.controller = self
        view.wantsLayer = true
        captureView = view
        window?.contentView = view
    }

    /// 构造背景透明且不参与事件命中的 SwiftUI hosting view。
    private func transparentHostingView<Content: View>(rootView: Content) -> NSView {
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        return hostingView
    }

    /// 子视图坐标系原点在窗口左下角，必须使用 (0,0)+size，不能用 NSScreen.frame（全局坐标）。
    private func layoutCaptureViewToFillWindow() {
        guard let contentView = window?.contentView else { return }
        captureView?.frame = contentView.bounds
    }

    /// 会话开始时固定鼠标所在屏幕的 `displayID`、逻辑 frame 和 `backingScaleFactor`，后续裁剪与预览不再随主屏变化。
    func startCapture(autoPickRegion: Bool = false) {
        let mouseLocation = NSEvent.mouseLocation
        let sourceApplication = resolvedSourceApplication(from: NSWorkspace.shared.frontmostApplication)
        let sourceBundleIdentifier = sourceApplication?.bundleIdentifier
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }
        guard captureSessionGate.begin() else { return }
        guard let sessionToken = captureSessionGate.currentToken else {
            captureSessionGate.end()
            return
        }

        let anchor = CGPoint(x: mouseLocation.x - screen.frame.minX, y: mouseLocation.y - screen.frame.minY)

        self.targetScreen = screen
        self.targetDisplayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        self.sourceApplication = sourceApplication

        isScrollCaptureMode = false
        selectionAdjustmentSession = nil
        isAutoRegionPicking = false
        autoRegionCandidates = []
        autoRegionPickToken = nil
        clearAutoRegionDiagnosticsState(finishAsCancelled: false)
        scrollFrames = []
        let captureScale = screen.backingScaleFactor
        activeScrollCaptureScale = captureScale

        ScreenCapture.shared.captureFullScreen(scale: captureScale, displayID: targetDisplayID) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.captureSessionGate.accepts(sessionToken) else { return }
                switch result {
                case .success(let data):
                    guard let image = NSImage(data: data) else {
                        self.cancelCapture()
                        return
                    }
                    let shouldAutoPick = autoPickRegion && (
                        Self.autoRegionDetectionMode == .model
                            || Self.isSupportedBrowser(bundleIdentifier: sourceBundleIdentifier)
                    )
                    self.screenImage = image
                    self.selectionRect = nil
                    self.startPoint = nil
                    self.currentMouseLocation = anchor
                    self.window?.setFrame(screen.frame, display: true)
                    self.layoutCaptureViewToFillWindow()
                    self.updateUI()

                    // 确保窗口在最顶层且激活
                    self.window?.level = .screenSaver
                    self.window?.makeKeyAndOrderFront(nil)
                    self.window?.makeFirstResponder(self.captureView)
                    NSApp.activate(ignoringOtherApps: true)

                    // 添加应用内按键监听（用于 ESC/Enter/S）
                    self.setupKeyEventMonitor()

                    if shouldAutoPick {
                        self.startAutoRegionPick(image: image, mouseInScreen: anchor)
                    }
                case .failure:
                    self.cancelCapture()
                }
            }
        }
    }


    /// 安装本地按键监听，在 SwiftUI 工具栏成为 key window 时仍把截屏快捷键送回当前会话。
    private func setupKeyEventMonitor() {
        // 先移除旧的
        if let monitor = localKeyEventMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyEventMonitor = nil
        }

        localKeyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyEvent(event)
            return nil
        }
    }

    /// 按优先级处理候选数字键、Escape 和 Return，并拒绝非当前会话按键。
    private func handleKeyEvent(_ event: NSEvent) {
        if handleAutoRegionCandidateShortcut(event) {
            return
        } else if event.keyCode == 53 { // ESC
            DispatchQueue.main.async { [weak self] in self?.cancelCapture() }
        } else if event.keyCode == 36 { // Enter
            DispatchQueue.main.async { [weak self] in
                if self?.isScrollCaptureMode == true {
                    self?.finishScrollCapture()
                } else if let rect = self?.selectionRect {
                    self?.captureAndUpload(rect: rect)
                }
            }
        } else if event.keyCode == 1 { // S 键
            DispatchQueue.main.async { [weak self] in
                if self?.selectionRect != nil && self?.isScrollCaptureMode == false {
                    self?.startScrollCaptureMode()
                }
            }
        }
    }

    /// 在自动候选可见时用数字键选择对应候选，并按键盘确认策略直接完成。
    private func handleAutoRegionCandidateShortcut(_ event: NSEvent) -> Bool {
        guard let index = autoRegionCandidateIndex(for: event),
              autoRegionCandidates.indices.contains(index) else {
            return false
        }

        let rect = autoRegionCandidates[index]
        confirmAutoRegion(
            rect,
            source: .keyboardShortcut,
            anchor: CGPoint(x: rect.midX, y: rect.midY)
        )
        return true
    }

    /// 将主键盘或数字键盘的 1...4 转为零基候选索引，其他按键返回 `nil`。
    private func autoRegionCandidateIndex(for event: NSEvent) -> Int? {
        switch event.keyCode {
        case 18, 83: return 0
        case 19, 84: return 1
        case 20, 85: return 2
        case 21, 86: return 3
        default: return nil
        }
    }


    /// 从控制器状态重建只读遮罩模型，并按需单独刷新放大镜。
    private func updateUI(showMagnifier: Bool = true) {
        let showsAdjustmentHandles = selectionRect != nil
            && startPoint == nil
            && autoRegionCandidates.isEmpty
            && !isAutoRegionPicking
            && !isScrollCaptureMode
        let overlayView = SelectionOverlayView(
            selectionRect: selectionRect,
            candidateRects: autoRegionCandidates,
            isScrollMode: isScrollCaptureMode,
            isAutoPicking: isAutoRegionPicking,
            showsAdjustmentHandles: showsAdjustmentHandles,
            scrollCaptureCount: scrollFrames.count,
            screenHeight: targetScreenFrame.height
        )
        captureView?.updateOverlay(with: overlayView)
        updateMagnifier(show: showMagnifier)
    }

    /// 仅在手动选区拖拽期间显示放大镜，自动候选和长截屏模式下隐藏。
    private func updateMagnifier(show: Bool = true) {
        let isToolbarVisible = toolbarWindow?.isVisible ?? false
        let shouldShow = show
            && !isScrollCaptureMode
            && autoRegionCandidates.isEmpty
            && (startPoint != nil || (!isToolbarVisible && selectionRect == nil))
        let image = shouldShow ? getMagnifierImage(at: currentMouseLocation) : nil
        captureView?.updateMagnifier(image: image, at: currentMouseLocation)
    }

    /// 将窗口逻辑点映射到锁定屏幕截图像素，裁取指针附近的小块供放大显示。
    private func getMagnifierImage(at point: CGPoint) -> NSImage? {
        let size: CGFloat = 60
        let rect = CGRect(x: point.x - size/2, y: point.y - size/2, width: size, height: size)
        guard let fullImage = screenImage,
              let cgImage = fullImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let cropped = CaptureGeometry.croppedImage(
                from: cgImage,
                selectionRect: rect,
                screenFrame: targetScreenFrame
              ) else { return nil }

        return NSImage(cgImage: cropped, size: rect.size)
    }


    // MARK: - Mouse Handlers

    /// 命中已有选区时启动移动/缩放会话，否则从按下点开始创建新选区。
    func handleMouseDown(_ event: NSEvent) {
        if isScrollCaptureMode { return }
        if isAutoRegionPicking { return }

        let point = event.locationInWindow

        if !autoRegionCandidates.isEmpty {
            if let candidate = autoRegionCandidates.first(where: { $0.insetBy(dx: -8, dy: -8).contains(point) }) {
                confirmAutoRegion(candidate, source: .pointer, anchor: point)
                return
            }
            recordAutoRegionDismissedToManual()
            autoRegionCandidates = []
        }

        if startPoint == nil, let rect = selectionRect {
            guard let action = CaptureSelectionGeometry.action(at: point, in: rect) else {
                NSCursor.arrow.set()
                return
            }

            selectionAdjustmentSession = CaptureSelectionAdjustmentSession(
                action: action,
                initialRect: rect,
                initialPoint: point
            )
            currentMouseLocation = point
            cursor(for: action).set()
            hideToolbar()
            updateUI(showMagnifier: false)
            return
        }

        // 工具栏显示后，遮罩区域点击不应清除选区，否则会留下无法退出的截屏层。
        if toolbarWindow?.isVisible == true {
            return
        }

        startPoint = point
        autoRegionPickToken = nil
        autoRegionCandidates = []
        // 开始拖拽选区
        selectionRect = nil
        hideToolbar()
        updateUI()
    }

    /// 依据固定起始几何更新调整会话，或用起点与当前点形成新的规范化矩形。
    func handleMouseDragged(_ event: NSEvent) {
        if isScrollCaptureMode { return }
        if isAutoRegionPicking { return }
        let current = event.locationInWindow
        currentMouseLocation = current
        let bounds = captureView?.bounds
            ?? CGRect(origin: .zero, size: targetScreenFrame.size)

        if let session = selectionAdjustmentSession {
            selectionRect = session.rect(at: current, within: bounds)
            updateUI(showMagnifier: false)
            return
        }

        guard let start = startPoint else { return }

        let boundedCurrent = CGPoint(
            x: min(max(current.x, bounds.minX), bounds.maxX),
            y: min(max(current.y, bounds.minY), bounds.maxY)
        )
        currentMouseLocation = boundedCurrent

        // 更新选区
        let minX = min(start.x, boundedCurrent.x)
        let minY = min(start.y, boundedCurrent.y)
        let width = abs(start.x - boundedCurrent.x)
        let height = abs(start.y - boundedCurrent.y)

        selectionRect = CGRect(x: minX, y: minY, width: width, height: height)
        updateUI()
    }

    /// 更新放大镜和手柄光标，但不改变选区或自动候选状态。
    func handleMouseMoved(_ event: NSEvent) {
        if isScrollCaptureMode { return }
        if isAutoRegionPicking {
            NSCursor.arrow.set()
            return
        }

        let mouseLoc = event.locationInWindow
        currentMouseLocation = mouseLoc

        if !autoRegionCandidates.isEmpty {
            updateMagnifier(show: false)
            NSCursor.arrow.set()
            return
        }

        if let toolbar = toolbarWindow, toolbar.isVisible, toolbar.frame.contains(window?.convertPoint(toScreen: mouseLoc) ?? .zero) {
            updateMagnifier(show: false)
            NSCursor.arrow.set()
            return
        }

        if let rect = selectionRect,
           let action = CaptureSelectionGeometry.action(at: mouseLoc, in: rect) {
            cursor(for: action).set()
        } else if selectionRect != nil {
            NSCursor.arrow.set()
        } else {
            NSCursor.crosshair.set()
        }

        updateMagnifier(show: selectionRect == nil)
    }

    /// 结束拖拽；有效选区显示工具栏，过小选区则回到等待选择状态。
    func handleMouseUp(_ event: NSEvent) {
        if isScrollCaptureMode { return }
        if isAutoRegionPicking { return }

        if selectionAdjustmentSession != nil {
            selectionAdjustmentSession = nil
            currentMouseLocation = event.locationInWindow
            if let rect = selectionRect,
               let action = CaptureSelectionGeometry.action(at: currentMouseLocation, in: rect) {
                cursor(for: action).set()
            } else {
                NSCursor.arrow.set()
            }
            if let rect = selectionRect {
                updateUI(showMagnifier: false)
                showToolbar(at: rect)
            }
            return
        }

        guard let rect = selectionRect,
              rect.width >= CaptureSelectionGeometry.minimumSize,
              rect.height >= CaptureSelectionGeometry.minimumSize else {
            selectionRect = nil
            startPoint = nil
            updateUI()
            return
        }

        startPoint = nil
        updateUI(showMagnifier: false)
        showToolbar(at: rect)
    }

    /// 处理窗口直接收到的按键，复用与本地监听相同的确认和取消规则。
    func handleKeyDown(_ event: NSEvent) {
        if handleAutoRegionCandidateShortcut(event) {
            return
        } else if event.keyCode == 53 { // ESC
            cancelCapture()
        } else if event.keyCode == 36 { // Enter
            if isScrollCaptureMode {
                finishScrollCapture()
            } else if let rect = selectionRect {
                captureAndUpload(rect: rect)
            }
        } else if event.keyCode == 1 { // S 键
            if selectionRect != nil && !isScrollCaptureMode {
                startScrollCaptureMode()
            }
        }
    }

    /// 不在遮罩视图内消费滚轮，避免与用于观察目标应用滚动的全局监听重复计数。
    func handleScrollWheel(_ event: NSEvent) {
        // 不在这里处理，由全局监听 handleGlobalScroll 处理
    }

    // MARK: - 长截屏采集

    /// 启动区域 SCStream 并保存首帧；流暂未产出完整帧时才用静态区域截图作为启动兜底。
    private func startScrollCaptureMode() {
        selectionAdjustmentSession = nil
        NSCursor.arrow.set()
        guard let rect = selectionRect else { return }
        scrollPreviewImage = nil
        scrollPreviewFollowState.reset()

        isScrollCaptureMode = true
        scrollFrames = []
        scrollPlanner.reset()
        scrollFrameRing.reset()
        scrollAreaCaptureContext = nil
        scrollStreamFailed = false
        pendingScrollCaptureWorkItem?.cancel()
        pendingScrollCaptureWorkItem = nil
        isScrollCaptureInFlight = false
        needsFollowUpScrollCommit = false
        lastScrollTime = Date()
        hideToolbar()

        updateUI()
        showScrollModeIndicator()

        isScrollCaptureInFlight = true
        Task { [weak self] in
            guard let self else { return }
            await self.bootstrapScrollCaptureStream(selectionRect: rect)
        }
    }

    /// 创建排除自身浮层的区域采集上下文，启动 SCStream，并以首个完整帧或静态截图播种拼接器。
    private func bootstrapScrollCaptureStream(selectionRect rect: CGRect) async {
        let scale = activeScrollCaptureScale
        let sessionToken = captureSessionGate.currentToken
        guard let sessionToken else {
            await MainActor.run { self.isScrollCaptureInFlight = false }
            return
        }

        do {
            let context = try await ScreenCapture.shared.prepareAreaCaptureContext(
                rect: displayCaptureRect(forWindowLocalSelection: rect),
                scale: scale,
                displayID: targetDisplayID,
                excludingWindowIDs: scrollExcludedWindowIDs()
            )
            await MainActor.run {
                guard self.isScrollCaptureMode,
                      self.captureSessionGate.accepts(sessionToken) else { return }
                self.scrollAreaCaptureContext = context
            }

            try await scrollStreamSource.start(
                context: context,
                frameHandler: { [weak self] frame in
                    self?.handleScrollStreamFrame(frame)
                },
                failureHandler: { [weak self] _ in
                    self?.scrollStreamFailed = true
                }
            )

            // 等待首帧；超时则 still 兜底。
            let firstFrame = await waitForFirstStreamFrame(timeout: 1.0)
            await MainActor.run {
                guard self.isScrollCaptureMode,
                      self.captureSessionGate.accepts(sessionToken) else {
                    self.isScrollCaptureInFlight = false
                    return
                }

                if let firstFrame {
                    let seedImage = NSImage(
                        cgImage: firstFrame.image,
                        size: self.scrollAreaCaptureContext?.logicalSize
                            ?? NSSize(width: firstFrame.image.width, height: firstFrame.image.height)
                    )
                    self.seedScrollCapture(
                        with: seedImage,
                        sequenceNumber: firstFrame.sequenceNumber,
                        scale: scale
                    ) {
                        self.isScrollCaptureInFlight = false
                        guard !self.scrollFrames.isEmpty else {
                            self.cancelCapture()
                            return
                        }
                        self.window?.ignoresMouseEvents = true
                        self.installScrollEventMonitor()
                    }
                } else {
                    self.captureStillScrollFrame(
                        physicalOffset: 0,
                        applySuddenDropProtection: true,
                        isSeedFrame: true
                    ) { progress in
                        self.isScrollCaptureInFlight = false
                        guard progress != nil, !self.scrollFrames.isEmpty else {
                            self.cancelCapture()
                            return
                        }
                        self.window?.ignoresMouseEvents = true
                        self.installScrollEventMonitor()
                    }
                }
            }
        } catch {
            await MainActor.run {
                guard self.isScrollCaptureMode,
                      self.captureSessionGate.accepts(sessionToken) else {
                    self.isScrollCaptureInFlight = false
                    return
                }
                self.scrollStreamFailed = true
                self.captureStillScrollFrame(
                    physicalOffset: 0,
                    applySuddenDropProtection: true,
                    isSeedFrame: true
                ) { progress in
                    self.isScrollCaptureInFlight = false
                    guard progress != nil, !self.scrollFrames.isEmpty else {
                        self.cancelCapture()
                        return
                    }
                    self.window?.ignoresMouseEvents = true
                    self.installScrollEventMonitor()
                }
            }
        }
    }

    /// 在限定时间内轮询 frame ring 的第一帧，超时后允许调用方走静态截图兜底。
    private func waitForFirstStreamFrame(timeout: TimeInterval) async -> ScrollStreamFrame? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let latest = await MainActor.run(body: { self.scrollFrameRing.latest }) {
                return latest
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return await MainActor.run { self.scrollFrameRing.latest }
    }

    /// 在主线程把完整流帧写入有界 ring，并唤醒等待新序列的提交请求。
    private func handleScrollStreamFrame(_ frame: ScrollStreamFrame) {
        guard isScrollCaptureMode else { return }
        scrollFrameRing.append(frame)
        guard !scrollFrames.isEmpty else { return }
        guard let rect = selectionRect,
              scrollPlanner.captureRequest(selectionHeight: rect.height, scale: activeScrollCaptureScale) != nil else {
            return
        }
        scheduleScrollStreamCommit()
    }

    /// 同时监听本地与全局滚轮，使目标应用保持前台时仍能观察选区内滚动。
    private func installScrollEventMonitor() {
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        scrollEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleGlobalScroll(event)
        }
    }

    /// 仅接受选区内的真实垂直滚动，并排除工具栏、预览等应用自身交互窗口。
    private func shouldTrackScrollEvent(_ event: NSEvent, selectionRect: CGRect) -> Bool {
        let mouseLocation = NSEvent.mouseLocation

        let windowMouseLocation: CGPoint
        if let captureWindow = window {
            let screenPoint = captureWindow.convertPoint(fromScreen: mouseLocation)
            windowMouseLocation = screenPoint
        } else {
            windowMouseLocation = mouseLocation
        }
        guard selectionRect.contains(windowMouseLocation) else { return false }

        if let indicatorWindow, indicatorWindow.frame.contains(mouseLocation) {
            return false
        }
        if let toolbarWindow, toolbarWindow.frame.contains(mouseLocation) {
            return false
        }

        return event.scrollingDeltaY != 0
    }

    /// 只接受发生在选区内且未落到交互面板上的滚轮事件；滚动量仅形成下一次视觉匹配的搜索先验。
    private func handleGlobalScroll(_ event: NSEvent) {
        guard isScrollCaptureMode, let rect = selectionRect else { return }
        guard shouldTrackScrollEvent(event, selectionRect: rect) else { return }

        let scale = activeScrollCaptureScale
        lastScrollTime = Date()

        guard scrollPlanner.recordScroll(
            deltaYPoints: event.scrollingDeltaY,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            selectionHeight: rect.height,
            scale: scale
        ) != nil else {
            pendingScrollCaptureWorkItem?.cancel()
            pendingScrollCaptureWorkItem = nil
            return
        }

        scheduleScrollStreamCommit()
    }

    /// 同一时刻只允许一个拼接任务；期间到达的新请求合并为一次后续提交，避免串行队列积压过期帧。
    private func scheduleScrollStreamCommit() {
        if isScrollCaptureInFlight {
            needsFollowUpScrollCommit = true
            return
        }

        pendingScrollCaptureWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isScrollCaptureMode, let rect = self.selectionRect else { return }
            guard let request = self.scrollPlanner.captureRequest(
                selectionHeight: rect.height,
                scale: self.activeScrollCaptureScale
            ) else { return }

            self.isScrollCaptureInFlight = true
            self.commitScrollCaptureFrame(
                physicalOffset: request.physicalOffset,
                applySuddenDropProtection: request.applySuddenDropProtection
            ) { [weak self] progress in
                guard let self else { return }
                self.isScrollCaptureInFlight = false
                let consumedOffset = progress?.consumedOffset ?? 0
                self.scrollPlanner.markCaptured(consumedOffset: consumedOffset)

                let shouldContinue = self.needsFollowUpScrollCommit
                    || self.scrollPlanner.captureRequest(
                        selectionHeight: rect.height,
                        scale: self.activeScrollCaptureScale
                    ) != nil
                self.needsFollowUpScrollCommit = false
                if shouldContinue {
                    self.scheduleScrollStreamCommit()
                }
            }
        }

        pendingScrollCaptureWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + ScrollCaptureTuning.commitCoalesceDelay,
            execute: workItem
        )
    }

    /// 只提交比上次更新的流帧，视觉拒绝的帧也推进序列号，避免同一坏帧被无限重试。
    private func commitScrollCaptureFrame(
        physicalOffset: Double,
        applySuddenDropProtection: Bool,
        completion: ((ScrollCaptureProgress?) -> Void)?
    ) {
        guard let sessionToken = captureSessionGate.currentToken else {
            completion?(nil)
            return
        }

        if let streamFrame = scrollFrameRing.latestFrame(after: scrollFrameRing.lastCommittedSequenceNumber) {
            let image = NSImage(
                cgImage: streamFrame.image,
                size: scrollAreaCaptureContext?.logicalSize
                    ?? NSSize(width: streamFrame.image.width, height: streamFrame.image.height)
            )
            processCommittedScrollImage(
                image,
                physicalOffset: physicalOffset,
                applySuddenDropProtection: applySuddenDropProtection,
                sequenceNumber: streamFrame.sequenceNumber,
                frameSource: .stream,
                sessionToken: sessionToken,
                completion: completion
            )
            return
        }

        captureStillScrollFrame(
            physicalOffset: physicalOffset,
            applySuddenDropProtection: applySuddenDropProtection,
            isSeedFrame: false,
            completion: completion
        )
    }

    /// 当流没有提供更新序列时截取同一冻结区域；该路径只作为流帧不可用的兜底。
    private func captureStillScrollFrame(
        physicalOffset: Double,
        applySuddenDropProtection: Bool,
        isSeedFrame: Bool,
        completion: ((ScrollCaptureProgress?) -> Void)?
    ) {
        guard let sessionToken = captureSessionGate.currentToken else {
            completion?(nil)
            return
        }

        let finishWithImage: (NSImage) -> Void = { [weak self] image in
            guard let self else { return }
            if isSeedFrame {
                self.seedScrollCapture(with: image, sequenceNumber: nil, scale: self.activeScrollCaptureScale) {
                    completion?(
                        ScrollCaptureProgress(
                            recordedOffset: 0,
                            consumedOffset: 0,
                            frameSource: .stillFallback
                        )
                    )
                }
                return
            }
            self.processCommittedScrollImage(
                image,
                physicalOffset: physicalOffset,
                applySuddenDropProtection: applySuddenDropProtection,
                sequenceNumber: nil,
                frameSource: .stillFallback,
                sessionToken: sessionToken,
                completion: completion
            )
        }

        if let context = scrollAreaCaptureContext {
            ScreenCapture.shared.captureAreaImage(context: context) { result in
                DispatchQueue.main.async {
                    guard case .success(let image) = result else {
                        completion?(
                            ScrollCaptureProgress(
                                recordedOffset: nil,
                                consumedOffset: 0,
                                frameSource: .stillFallback
                            )
                        )
                        return
                    }
                    finishWithImage(image)
                }
            }
            return
        }

        guard let rect = selectionRect else {
            completion?(nil)
            return
        }
        let captureRect = displayCaptureRect(forWindowLocalSelection: rect)
        ScreenCapture.shared.captureArea(
            rect: captureRect,
            scale: activeScrollCaptureScale,
            displayID: targetDisplayID,
            excludingWindowIDs: scrollExcludedWindowIDs()
        ) { result in
            DispatchQueue.main.async {
                guard case .success(let data) = result, let image = NSImage(data: data) else {
                    completion?(
                        ScrollCaptureProgress(
                            recordedOffset: nil,
                            consumedOffset: 0,
                            frameSource: .stillFallback
                        )
                    )
                    return
                }
                finishWithImage(image)
            }
        }
    }

    /// 用首张区域图初始化全分辨率帧集、降采样预览和已提交流序列。
    private func seedScrollCapture(
        with image: NSImage,
        sequenceNumber: Int?,
        scale: CGFloat,
        completion: (() -> Void)? = nil
    ) {
        let previewMaximumPixelWidth = ScrollPreviewResolution.maximumPixelWidth(
            backingScaleFactor: scale
        )
        let sessionToken = captureSessionGate.currentToken
        scrollStitchQueue.async { [weak self] in
            guard let self else { return }
            let previewImage = self.scrollStitcher.startStitching(
                with: image,
                previewMaximumPixelWidth: previewMaximumPixelWidth
            )
            DispatchQueue.main.async {
                guard self.isScrollCaptureMode else {
                    completion?()
                    return
                }
                if let sessionToken, !self.captureSessionGate.accepts(sessionToken) {
                    completion?()
                    return
                }
                self.scrollFrames = [CapturedFrame(image: image, offset: 0)]
                self.scrollPreviewImage = previewImage
                self.scrollFrameRing.markCommitted(sequenceNumber: sequenceNumber)
                self.updateScrollIndicator()
                completion?()
            }
        }
    }

    /// 在串行拼接队列解析位移，并只把接受结果回写帧集、planner 水位和预览。
    private func processCommittedScrollImage(
        _ image: NSImage,
        physicalOffset: Double,
        applySuddenDropProtection: Bool,
        sequenceNumber: Int?,
        frameSource: ScrollCaptureFrameSourceKind,
        sessionToken: CaptureSessionGate.Token,
        completion: ((ScrollCaptureProgress?) -> Void)?
    ) {
        guard physicalOffset > 0 else {
            scrollFrameRing.markCommitted(sequenceNumber: sequenceNumber)
            completion?(
                ScrollCaptureProgress(
                    recordedOffset: nil,
                    consumedOffset: 0,
                    frameSource: frameSource
                )
            )
            return
        }

        scrollStitchQueue.async { [weak self] in
            guard let self else { return }
            let outcome = self.scrollStitcher.addImage(
                image,
                physicalOffset: physicalOffset,
                applySuddenDropProtection: applySuddenDropProtection
            )

            DispatchQueue.main.async {
                guard self.isScrollCaptureMode,
                      self.captureSessionGate.accepts(sessionToken) else { return }

                // 无论接受或拒绝，都推进 ring，避免对同一流帧死循环重试。
                self.scrollFrameRing.markCommitted(sequenceNumber: sequenceNumber)

                switch outcome {
                case .accepted(let result):
                    self.scrollRejectStreak = 0
                    self.scrollCaptureStatusHint = nil
                    self.scrollFrames.append(
                        CapturedFrame(
                            image: image,
                            offset: result.resolvedOffset,
                            physicalOffset: physicalOffset,
                            allowsOffsetStabilization: applySuddenDropProtection
                        )
                    )
                    if result.resolvedOffset > 0 {
                        self.scrollPreviewImage = result.previewImage
                    }
                    let consumedOffset = CaptureGeometry.safeConsumedOffset(
                        recordedOffset: result.resolvedOffset,
                        physicalOffset: physicalOffset
                    )
                    self.updateScrollIndicator()
                    completion?(
                        ScrollCaptureProgress(
                            recordedOffset: result.resolvedOffset,
                            consumedOffset: consumedOffset,
                            frameSource: frameSource
                        )
                    )
                case .rejected:
                    self.scrollRejectStreak += 1
                    if self.scrollRejectStreak >= ScrollCaptureTuning.rejectHintThreshold {
                        self.scrollCaptureStatusHint = self.scrollStreamFailed
                            ? "采集不稳定，请减速后继续"
                            : "滚动过快，请减速"
                    }
                    self.updateScrollIndicator()
                    completion?(
                        ScrollCaptureProgress(
                            recordedOffset: nil,
                            consumedOffset: 0,
                            frameSource: frameSource
                        )
                    )
                }
            }
        }
    }

    /// 将窗口内 AppKit 选区转换为 ScreenCaptureKit 所需的目标显示器局部逻辑矩形。
    private func displayCaptureRect(forWindowLocalSelection rect: CGRect) -> CGRect {
        let screenHeight = targetScreenFrame.height
        return CGRect(
            x: rect.origin.x,
            y: screenHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// 收集遮罩、工具栏、指示器和预览窗口 ID，防止它们被区域流采入长图。
    private func scrollExcludedWindowIDs() -> [CGWindowID] {
        var excludedIDs: [CGWindowID] = []
        if let win = window { excludedIDs.append(CGWindowID(win.windowNumber)) }
        if let ind = indicatorWindow { excludedIDs.append(CGWindowID(ind.windowNumber)) }
        if let prv = previewWindow { excludedIDs.append(CGWindowID(prv.windowNumber)) }
        if let tb = toolbarWindow { excludedIDs.append(CGWindowID(tb.windowNumber)) }
        return excludedIDs
    }


    /// 在选区下方创建不可交互指示器，并在侧边创建可复制的预览窗口。
    private func showScrollModeIndicator() {
        guard let rect = selectionRect else { return }
        let screenFrame = targetScreenFrame
        let screenSelection = screenRect(fromWindowLocal: rect)

        indicatorWindow = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        indicatorWindow?.isOpaque = false
        indicatorWindow?.backgroundColor = .clear
        indicatorWindow?.level = .screenSaver + 1

        previewWindow = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        previewWindow?.isOpaque = false
        previewWindow?.backgroundColor = .clear
        previewWindow?.level = .screenSaver + 1

        updateScrollIndicator()

        let layout = ScrollCaptureOverlayLayout.frames(
            selectionInScreen: screenSelection,
            screenFrame: screenFrame
        )

        indicatorWindow?.setFrame(layout.indicator, display: true)
        indicatorWindow?.makeKeyAndOrderFront(nil)

        if let previewFrame = layout.preview {
            previewWindow?.ignoresMouseEvents = !layout.previewAcceptsMouseEvents
            previewWindow?.setFrame(previewFrame, display: true)
            previewWindow?.makeKeyAndOrderFront(nil)
        }
    }

    /// 用已接受帧数、拼接状态和拒帧提示刷新长截屏两个浮层。
    private func updateScrollIndicator(isStitching: Bool = false) {
        let indicatorView = ScrollModeIndicatorView {
            self.finishScrollCapture()
        } onDownload: {
            self.downloadScrollCaptureToDownloads()
        } onCancel: {
            self.cancelCapture()
        }
        indicatorWindow?.contentView = transparentHostingView(rootView: indicatorView)

        let shouldAutoScrollToBottom = scrollPreviewFollowState.shouldScroll(
            frameCount: scrollFrames.count
        )
        let previewView = ScrollPreviewView(
            image: scrollPreviewImage ?? scrollFrames.first?.image,
            frameCount: scrollFrames.count,
            isStitching: isStitching,
            statusHint: scrollCaptureStatusHint,
            shouldAutoScrollToBottom: shouldAutoScrollToBottom,
            onCopy: { [weak self] in self?.copyCurrentScrollCapture() }
        )
        previewWindow?.contentView = transparentHostingView(rootView: previewView)
    }

    /// 将当前已解析帧按全分辨率 offsets 合成后复制，不使用降采样预览作为输出。
    private func copyCurrentScrollCapture() {
        let frames = scrollFrames
        let scale = activeScrollCaptureScale
        guard !frames.isEmpty,
              let sessionToken = captureSessionGate.currentToken else { return }

        scrollStitchQueue.async { [weak self] in
            guard let self else { return }
            guard let image = self.scrollStitcher.stitchResolved(frames: frames, scale: scale) else {
                DispatchQueue.main.async {
                    guard self.captureSessionGate.accepts(sessionToken) else { return }
                    self.presentScrollCaptureFailureAlert(message: "长图生成失败，无法复制到剪贴板。")
                }
                return
            }

            DispatchQueue.main.async {
                guard self.captureSessionGate.accepts(sessionToken) else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
        }
    }

    /// 从“完成”动作进入带上传策略的统一收尾流程。
    private func finishScrollCapture() {
        finalizeScrollCapture(policy: .completion, dismissAfterSuccess: true)
    }

    /// 标记会话正在收尾并更新浮层，阻止新的滚动请求进入提交队列。
    private func beginScrollCaptureFinalization(isStitching: Bool) {
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
            scrollEventMonitor = nil
        }
        pendingScrollCaptureWorkItem?.cancel()
        pendingScrollCaptureWorkItem = nil

        indicatorWindow?.orderOut(nil)
        indicatorWindow = nil
        updateScrollIndicator(isStitching: isStitching)

        window?.ignoresMouseEvents = false
        window?.orderOut(nil)
    }

    /// 停止事件监听后等待在途拼接和流画面稳定，再补一帧不启用突降保护的真实尾部。
    private func finalizeScrollCapture(
        policy: ScrollCaptureOutputPolicy,
        dismissAfterSuccess: Bool
    ) {
        beginScrollCaptureFinalization(isStitching: true)

        performTailCaptureIfNeeded { [weak self] in
            self?.completeScrollCapture(policy: policy, dismissAfterSuccess: dismissAfterSuccess)
        }
    }

    /// 在恢复可交互状态后展示收尾失败原因，避免错误弹窗被截屏遮罩挡住。
    private func presentScrollCaptureFailureAlert(message: String) {
        let alert = NSAlert()
        alert.messageText = "长截屏失败"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    /// 根据 planner 未消费滚动量决定是否补尾帧；无足够尾部位移时直接完成。
    private func performTailCaptureIfNeeded(completion: @escaping () -> Void) {
        guard let rect = selectionRect else {
            completion()
            return
        }

        if isScrollCaptureInFlight {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                self?.performTailCaptureIfNeeded(completion: completion)
            }
            return
        }

        let settleElapsed = Date().timeIntervalSince(lastScrollTime)
        if settleElapsed < ScrollCaptureTuning.tailCaptureSettleDelay {
            let remainingDelay = ScrollCaptureTuning.tailCaptureSettleDelay - settleElapsed
            DispatchQueue.main.asyncAfter(deadline: .now() + remainingDelay) { [weak self] in
                self?.performTailCaptureIfNeeded(completion: completion)
            }
            return
        }

        guard let request = scrollPlanner.tailCaptureRequest(selectionHeight: rect.height, scale: activeScrollCaptureScale) else {
            completion()
            return
        }

        isScrollCaptureInFlight = true
        commitScrollCaptureFrame(
            physicalOffset: request.physicalOffset,
            applySuddenDropProtection: request.applySuddenDropProtection
        ) { [weak self] progress in
            guard let self = self else { return }
            self.isScrollCaptureInFlight = false
            let consumedOffset = progress?.consumedOffset ?? 0
            self.scrollPlanner.markCaptured(consumedOffset: consumedOffset)
            guard consumedOffset > 0 else {
                completion()
                return
            }
            if self.scrollPlanner.tailCaptureRequest(selectionHeight: rect.height, scale: self.activeScrollCaptureScale) != nil {
                self.performTailCaptureIfNeeded(completion: completion)
                return
            }
            completion()
        }
    }

    /// 以采集阶段确认的 offsets 全分辨率重组；完成与下载共享诊断，只有完成动作允许上传。
    private func completeScrollCapture(
        policy: ScrollCaptureOutputPolicy,
        dismissAfterSuccess: Bool
    ) {
        let frames = scrollFrames
        let scale = activeScrollCaptureScale
        guard !frames.isEmpty else {
            resetScrollMode()
            previewWindow?.orderOut(nil)
            previewWindow = nil
            return
        }
        guard let sessionToken = captureSessionGate.currentToken else { return }

        scrollStitchQueue.async { [weak self] in
            guard let self = self else { return }
            guard let finalImage = self.scrollStitcher.stitchResolved(frames: frames, scale: scale) else {
                DispatchQueue.main.async {
                    guard self.captureSessionGate.accepts(sessionToken) else { return }
                    self.presentScrollCaptureFailureAlert(message: "长图生成失败，请减速后重试或保存已采集内容。")
                    self.previewWindow?.orderOut(nil)
                    self.previewWindow = nil
                    self.resetScrollMode()
                }
                return
            }
            _ = self.scrollStitcher.finishStitching()
            let finalData = finalImage.pngData()

            DispatchQueue.main.async {
                guard self.captureSessionGate.accepts(sessionToken) else { return }

                if policy.recordsDiagnostics {
                    do {
                        _ = try ScrollCaptureDiagnosticsStore.saveRecent(
                            frames: frames,
                            result: finalImage,
                            scale: scale
                        )
                        NotificationCenter.default.post(name: .scrollCaptureDiagnosticsChanged, object: nil)
                    } catch {
                        print("保存长截屏诊断记录失败: \(error.localizedDescription)")
                    }
                }

                if policy == .completion {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([finalImage])
                    if policy.uploads, let data = finalData {
                        UploadManager.shared.upload(imageData: data, type: "scroll")
                    }
                } else if policy == .download, let data = finalData {
                    self.saveImageDataToDownloads(data, filenamePrefix: "ScrollScreenshot")
                }

                self.previewWindow?.orderOut(nil)
                self.previewWindow = nil
                if dismissAfterSuccess {
                    self.resetScrollMode()
                } else {
                    self.cancelCapture(restoreSourceApplication: false)
                }
            }
        }
    }

    /// 停止流与事件监听，清空 ring、planner、拼接状态和浮层，恢复普通区域截屏。
    private func resetScrollMode() {
        captureSessionGate.end()
        isScrollCaptureMode = false
        selectionAdjustmentSession = nil
        scrollPreviewImage = nil
        scrollRejectStreak = 0
        scrollCaptureStatusHint = nil
        window?.ignoresMouseEvents = false // 恢复正常响应
        scrollFrames = []
        scrollPlanner.reset()
        scrollFrameRing.reset()
        scrollAreaCaptureContext = nil
        scrollStreamFailed = false
        scrollStreamSource.stop()
        pendingScrollCaptureWorkItem?.cancel()
        pendingScrollCaptureWorkItem = nil
        isScrollCaptureInFlight = false
        needsFollowUpScrollCommit = false
        selectionRect = nil
        screenImage = nil
        scrollStitchQueue.async { [scrollStitcher] in
            _ = scrollStitcher.finishStitching()
        }
    }

    /// 将窗口内选区矩形转换为屏幕坐标（独立 NSPanel/NSWindow 的 setFrame 使用屏幕坐标系）
    private func screenRect(fromWindowLocal rect: CGRect) -> CGRect {
        guard let window = window else { return rect }
        let screenOrigin = window.convertPoint(toScreen: NSPoint(x: rect.origin.x, y: rect.origin.y))
        return CGRect(origin: screenOrigin, size: rect.size)
    }

    /// 工具栏/面板使用屏幕坐标定位（setFrame 为屏幕坐标系）
    private func screenToolbarFrame(forWindowLocalSelection rect: CGRect, size: NSSize, belowSelectionGap: CGFloat = 10) -> NSRect {
        let screenSelection = screenRect(fromWindowLocal: rect)
        let visibleFrame = targetScreen?.visibleFrame ?? targetScreenFrame
        return CaptureToolbarLayout.frame(
            selectionInScreen: screenSelection,
            visibleFrame: visibleFrame,
            toolbarSize: size,
            gap: belowSelectionGap
        )
    }

    // MARK: - Toolbar

    /// 依据目标屏幕可见区域定位 key-capable 工具栏，并保持其层级高于截屏遮罩。
    private func showToolbar(at rect: CGRect) {
        if toolbarWindow == nil {
            toolbarWindow = CaptureToolbarWindowConfiguration.makePanel()
        }

        let toolbarView = AnnotationToolbarView(
            onOCR: { self.handleOCR() },
            onDownload: { self.downloadToDownloads() },
            onScrollCapture: { self.startScrollCaptureMode() },
            onComplete: { if let r = self.selectionRect { self.captureAndUpload(rect: r) } },
            onCancel: { self.cancelCapture() }
        )

        let hostingView = transparentHostingView(rootView: toolbarView)
        toolbarWindow?.contentView = hostingView

        let tbSize = hostingView.fittingSize
        let toolbarFrame = screenToolbarFrame(forWindowLocalSelection: rect, size: tbSize)

        toolbarWindow?.setFrame(toolbarFrame, display: true)
        window?.ignoresMouseEvents = false
        installToolbarOutsideClickMonitor()
        toolbarWindow?.orderFrontRegardless()
        toolbarWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 监听全局首击；仅点击工具栏外部时取消截屏，工具栏内部事件继续交给按钮。
    private func installToolbarOutsideClickMonitor() {
        if let monitor = toolbarOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
        }

        toolbarOutsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self,
                      let toolbarWindow = self.toolbarWindow,
                      toolbarWindow.isVisible else { return }

                let action = CaptureToolbarOutsideClickPolicy.action(
                    toolbarFrame: toolbarWindow.frame,
                    clickLocation: NSEvent.mouseLocation
                )

                if action == .keepToolbar {
                    return
                }

                self.cancelCapture()
            }
        }
    }

    /// 移除外部点击监听并关闭面板，避免监听泄漏到下一次会话。
    private func hideToolbar() {
        if let monitor = toolbarOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            toolbarOutsideClickMonitor = nil
        }
        toolbarWindow?.orderOut(nil)
        if !isScrollCaptureMode {
            window?.ignoresMouseEvents = false
        }
    }

    /// 使当前 Token 失效、清理所有浮层与监听，并按需把焦点还给原前台应用。
    func cancelCapture(restoreSourceApplication: Bool = true) {
        finishAutoRegionDiagnosticsIfNeeded(reason: .cancelled)
        let appToRestore = restoreSourceApplication ? sourceApplication : nil
        sourceApplication = nil
        autoRegionPickToken = nil
        selectionAdjustmentSession = nil
        isAutoRegionPicking = false
        autoRegionCandidates = []
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
            scrollEventMonitor = nil
        }
        if let monitor = localKeyEventMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyEventMonitor = nil
        }
        previewWindow?.orderOut(nil)
        previewWindow = nil
        indicatorWindow?.orderOut(nil)
        indicatorWindow = nil
        window?.ignoresMouseEvents = false
        window?.orderOut(nil)
        hideToolbar()
        resetScrollMode()
        restoreFocus(to: appToRestore)
        NSCursor.arrow.set()
    }

    /// 只对受支持浏览器的源窗口裁图分析，并用会话 Token/超时防止迟到候选覆盖手动选择。
    private func startAutoRegionPick(image: NSImage, mouseInScreen: CGPoint) {
        let diagnosticsEnabled = AutoRegionDiagnosticsSession.isEnabledInBundle()
        var diagnosticsSession: AutoRegionDiagnosticsSession?
        if diagnosticsEnabled {
            do {
                let session = try AutoRegionDiagnosticsSession()
                diagnosticsSession = session
                autoRegionDiagnosticsSession = session
                session.updateInput { input in
                    input.targetDisplayID = self.targetDisplayID
                    input.backingScaleFactor = Double(self.targetScreen?.backingScaleFactor ?? 1)
                    input.screenLogicalRect = AutoRegionDiagRect(
                        self.targetScreenFrame,
                        space: .screenLocalLogicalBottomLeft
                    )
                    if let cgFull = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        input.screenImagePixelSize = AutoRegionDiagSize(width: cgFull.width, height: cgFull.height)
                    }
                    input.sourceBundleIdentifier = self.sourceApplication?.bundleIdentifier
                }
            } catch {
                print(
                    "[\(AutoRegionDiagnosticsFormatting.consoleTimestamp())] [CaptureWindowController.swift] 创建自动拾取诊断会话失败"
                )
            }
        } else {
            autoRegionDiagnosticsSession = nil
        }

        guard targetScreen != nil else {
            recordAutoRegionInputPreparationFailure(
                "targetScreenMissing",
                message: "目标屏幕缺失，已退回手动框选",
                session: diagnosticsSession
            )
            return
        }

        let token = UUID()
        let targetSize = targetScreenFrame.size
        guard let pickBounds = sourceWindowBoundsInTargetScreen(containing: mouseInScreen) else {
            recordAutoRegionInputPreparationFailure(
                "sourceWindowNotFound",
                message: "未找到源窗口，已退回手动框选",
                session: diagnosticsSession
            )
            return
        }
        guard pickBounds.contains(mouseInScreen) else {
            diagnosticsSession?.updateInput {
                $0.sourceWindowRectInScreen = AutoRegionDiagRect(
                    pickBounds,
                    space: .screenLocalLogicalBottomLeft
                )
            }
            recordAutoRegionInputPreparationFailure(
                "mouseOutsideSourceWindow",
                message: "鼠标不在源窗口内，已退回手动框选",
                session: diagnosticsSession
            )
            return
        }
        guard let analysisImage = Self.croppedAutoRegionImage(
            image,
            rect: pickBounds,
            fullSize: targetSize
        ) else {
            diagnosticsSession?.updateInput {
                $0.sourceWindowRectInScreen = AutoRegionDiagRect(
                    pickBounds,
                    space: .screenLocalLogicalBottomLeft
                )
            }
            recordAutoRegionInputPreparationFailure(
                "sourceCropFailed",
                message: "源窗口裁剪失败，已退回手动框选",
                session: diagnosticsSession
            )
            return
        }
        guard let cgImage = analysisImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            recordAutoRegionInputPreparationFailure(
                "cgImageConversionFailed",
                message: "分析图像转换失败，已退回手动框选",
                session: diagnosticsSession
            )
            return
        }

        let analysisTargetSize = pickBounds.size
        let analysisOffset = pickBounds.origin
        autoRegionDiagnosticsAnalysisOffset = analysisOffset
        autoRegionDiagnosticsAnalysisTargetSize = analysisTargetSize
        autoRegionDiagnosticsImagePixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        autoRegionDiagnosticsEngineLocalRects = []
        autoRegionDiagnosticsPresentedScreenRects = []
        autoRegionDiagnosticsOriginalCandidateRect = nil
        autoRegionDiagnosticsConfirmationSource = nil
        autoRegionDiagnosticsDidPresentCandidates = false

        diagnosticsSession?.updateInput { input in
            input.sourceWindowRectInScreen = AutoRegionDiagRect(
                pickBounds,
                space: .screenLocalLogicalBottomLeft
            )
            input.analysisTargetSize = AutoRegionDiagSize(analysisTargetSize)
            input.analysisImagePixelSize = AutoRegionDiagSize(width: cgImage.width, height: cgImage.height)
            input.scaleX = Double(CGFloat(cgImage.width) / max(analysisTargetSize.width, 1))
            input.scaleY = Double(CGFloat(cgImage.height) / max(analysisTargetSize.height, 1))
            input.analysisOffsetInScreen = ["x": Double(analysisOffset.x), "y": Double(analysisOffset.y)]
        }
        diagnosticsSession?.appendEvent(
            "sourceWindowResolved",
            message: "已解析源窗口并完成裁剪",
            sourceFile: "CaptureWindowController.swift"
        )
        diagnosticsSession?.saveAnalysisInputPNG(cgImage)

        autoRegionPickToken = token
        isAutoRegionPicking = true
        updateUI(showMagnifier: false)
        let didFinish = AutoRegionPickFinishFlag()

        DispatchQueue.main.asyncAfter(deadline: .now() + autoRegionPickTimeout) { [weak self] in
            guard let self, self.autoRegionPickToken == token, !didFinish.value else { return }
            didFinish.value = true
            self.autoRegionPickToken = nil
            self.isAutoRegionPicking = false
            self.updateUI()
            self.recordAutoRegionPresentationFailure(.controllerTimeout, engineCount: 0)
            self.autoRegionDiagnosticsSession?.setAnalysisOutcome(.controllerTimeout)
            self.autoRegionDiagnosticsSession?.appendEvent(
                "controllerTimedOut",
                message: "外层 5 秒超时，未展示候选",
                sourceFile: "CaptureWindowController.swift"
            )
        }

        let detectionMode = Self.autoRegionDetectionMode
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                switch detectionMode {
                case .model:
                    let results = try FeedCardRegionPredictor.predict(
                        cgImage: cgImage,
                        targetSize: analysisTargetSize
                    )
                    DispatchQueue.main.async {
                        guard let self,
                              self.autoRegionPickToken == token,
                              !didFinish.value else { return }
                        if let diagnosticsSession,
                           self.autoRegionDiagnosticsSession === diagnosticsSession {
                            diagnosticsSession.appendEvent(
                                "modelInferenceCompleted",
                                message: results.isEmpty
                                    ? "内容卡片模型未返回候选"
                                    : "内容卡片模型返回 \(results.count) 个候选",
                                sourceFile: "FeedCardRegionPredictor.swift",
                                fields: [
                                    "count": "\(results.count)",
                                    "confidences": results.map {
                                        String(format: "%.6f", $0.confidence)
                                    }.joined(separator: ",")
                                ]
                            )
                        }
                        self.handleAutoRegionEngineSuccess(
                            results: results,
                            token: token,
                            didFinish: didFinish,
                            analysisOffset: analysisOffset,
                            mouseInScreen: mouseInScreen
                        )
                    }
                case .legacy:
                    if let diagnosticsSession {
                        let package = try AutoRegionEngine.candidatesWithDiagnostics(
                            cgImage: cgImage,
                            targetSize: analysisTargetSize,
                            limit: AutoRegionEngine.defaultLimit
                        )
                        DispatchQueue.main.async {
                            guard let self,
                                  self.autoRegionPickToken == token,
                                  !didFinish.value else { return }
                            if self.autoRegionDiagnosticsSession === diagnosticsSession {
                                diagnosticsSession.applyEnginePackage(package)
                                diagnosticsSession.appendEvent(
                                    package.analysis.visualWait.completedBeforeDeadline
                                        ? "visualWaitCompleted"
                                        : "visualWaitTimedOut",
                                    message: package.analysis.visualWait.completedBeforeDeadline
                                        ? "视觉分析在时限内完成"
                                        : "视觉分析在 0.8 秒内未完成，Picker 使用空视觉线索或已完成结果",
                                    sourceFile: "AutoRegionImageAnalyzer.swift"
                                )
                                diagnosticsSession.setDecisionOverlayModel(
                                    AutoRegionOverlayBuilder.decisionModel(
                                        from: package.analysis,
                                        picker: package.picker,
                                        analysisLogicalSize: analysisTargetSize,
                                        imagePixelSize: CGSize(width: cgImage.width, height: cgImage.height)
                                    )
                                )
                            }
                            self.handleAutoRegionEngineSuccess(
                                results: package.candidates,
                                token: token,
                                didFinish: didFinish,
                                analysisOffset: analysisOffset,
                                mouseInScreen: mouseInScreen
                            )
                        }
                    } else {
                        let results = try AutoRegionEngine.candidates(
                            cgImage: cgImage,
                            targetSize: analysisTargetSize,
                            limit: AutoRegionEngine.defaultLimit
                        )
                        DispatchQueue.main.async {
                            self?.handleAutoRegionEngineSuccess(
                                results: results,
                                token: token,
                                didFinish: didFinish,
                                analysisOffset: analysisOffset,
                                mouseInScreen: mouseInScreen
                            )
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.autoRegionPickToken == token, !didFinish.value else { return }
                    didFinish.value = true
                    self.autoRegionPickToken = nil
                    self.isAutoRegionPicking = false
                    self.updateUI()
                    self.recordAutoRegionPresentationFailure(.engineError, engineCount: 0)
                    let isModelFailure = detectionMode == .model
                    let analysisOutcome: AutoRegionAnalysisOutcome =
                        isModelFailure ? .engineError : .ocrFailed
                    let stage = isModelFailure ? "modelInference" : "ocr"
                    let message = isModelFailure
                        ? "内容卡片模型推理失败，已退回手动框选"
                        : "OCR 识别失败，已退回手动框选"
                    let event = isModelFailure ? "modelInferenceFailed" : "ocrFailed"
                    let sourceFile = isModelFailure
                        ? "FeedCardRegionPredictor.swift"
                        : "AutoRegionImageAnalyzer.swift"
                    self.autoRegionDiagnosticsSession?.setAnalysisOutcome(analysisOutcome)
                    let nsError = error as NSError
                    self.autoRegionDiagnosticsSession?.recordError(
                        AutoRegionDiagError(
                            stage: stage,
                            operation: "perform",
                            outcome: analysisOutcome.rawValue,
                            message: message,
                            errorDomain: nsError.domain,
                            errorCode: nsError.code
                        )
                    )
                    self.autoRegionDiagnosticsSession?.appendEvent(
                        event,
                        message: message,
                        sourceFile: sourceFile,
                        fields: [
                            "errorDomain": nsError.domain,
                            "errorCode": "\(nsError.code)"
                        ]
                    )
                }
            }
        }
    }

    private func handleAutoRegionEngineSuccess(
        results: [AutoRegionPickResult],
        token: UUID,
        didFinish: AutoRegionPickFinishFlag,
        analysisOffset: CGPoint,
        mouseInScreen: CGPoint
    ) {
        guard autoRegionPickToken == token, !didFinish.value else {
            if autoRegionPickToken != token {
                recordAutoRegionPresentationFailure(.staleToken, engineCount: results.count)
            }
            return
        }
        didFinish.value = true
        autoRegionPickToken = nil
        isAutoRegionPicking = false
        updateUI()
        autoRegionDiagnosticsSession?.setAnalysisOutcome(
            results.isEmpty ? .noCandidates : .candidatesProduced
        )

        autoRegionDiagnosticsEngineLocalRects = results.map(\.rect)
        let session = autoRegionDiagnosticsSession
        // 必须在 updatePresentation 之外读取 summary，避免对 summary 的排他访问冲突（会 SIGABRT）。
        let finalCandidates = session?.summarySnapshot.picker.finalCandidates ?? []
        session?.updatePresentation { presentation in
            presentation.engineCompletedBeforeControllerTimeout = true
            presentation.engineResultCount = results.count
            presentation.candidates = results.enumerated().map { index, result in
                AutoRegionPresentedCandidateDiag(
                    index: index,
                    proposalID: finalCandidates.indices.contains(index)
                        ? finalCandidates[index].proposalID
                        : nil,
                    engineLocalRect: AutoRegionDiagRect(
                        result.rect,
                        space: .analysisLocalLogicalBottomLeft
                    ),
                    screenLocalRect: AutoRegionDiagRect(
                        result.rect.offsetBy(dx: analysisOffset.x, dy: analysisOffset.y),
                        space: .screenLocalLogicalBottomLeft
                    ),
                    confidence: result.confidence
                )
            }
        }

        guard selectionRect == nil else {
            recordAutoRegionPresentationFailure(.manualSelectionAlreadyStarted, engineCount: results.count)
            return
        }
        guard startPoint == nil else {
            recordAutoRegionPresentationFailure(.manualSelectionAlreadyStarted, engineCount: results.count)
            return
        }
        guard !isScrollCaptureMode else {
            recordAutoRegionPresentationFailure(.scrollCaptureStarted, engineCount: results.count)
            finishAutoRegionDiagnosticsIfNeeded(reason: .noFurtherAction)
            return
        }
        guard window?.isVisible == true else {
            recordAutoRegionPresentationFailure(.windowHidden, engineCount: results.count)
            finishAutoRegionDiagnosticsIfNeeded(reason: .noFurtherAction)
            return
        }
        guard !results.isEmpty else {
            recordAutoRegionPresentationFailure(.emptyResult, engineCount: 0)
            autoRegionDiagnosticsSession?.setAnalysisOutcome(.noCandidates)
            return
        }

        currentMouseLocation = mouseInScreen
        let presented = results.map {
            $0.rect.offsetBy(dx: analysisOffset.x, dy: analysisOffset.y)
        }
        autoRegionCandidates = presented
        autoRegionDiagnosticsPresentedScreenRects = presented
        autoRegionDiagnosticsDidPresentCandidates = true
        autoRegionDiagnosticsSession?.updatePresentation {
            $0.presented = true
            $0.failureReason = nil
        }
        autoRegionDiagnosticsSession?.appendEvent(
            "candidatesPresented",
            message: "已在覆盖层展示 \(presented.count) 个候选",
            sourceFile: "CaptureWindowController.swift",
            fields: ["count": "\(presented.count)"]
        )
        updateUI(showMagnifier: false)
    }

    /// 把源窗口逻辑矩形换算到完整屏幕截图像素并裁剪，保持多倍率显示器上的边界一致。
    private static func croppedAutoRegionImage(_ image: NSImage, rect: CGRect, fullSize: CGSize) -> NSImage? {
        guard rect.width > 0, rect.height > 0, fullSize.width > 0, fullSize.height > 0,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let scaleX = CGFloat(cgImage.width) / fullSize.width
        let scaleY = CGFloat(cgImage.height) / fullSize.height
        let cropRect = CGRect(
            x: rect.minX * scaleX,
            y: (fullSize.height - rect.maxY) * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
        .integral
        .intersection(CGRect(x: 0, y: 0, width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))

        guard !cropRect.isNull,
              cropRect.width > 0,
              cropRect.height > 0,
              let cropped = cgImage.cropping(to: cropRect) else {
            return nil
        }

        return NSImage(cgImage: cropped, size: rect.size)
    }

    private func recordAutoRegionPresentationFailure(
        _ reason: AutoRegionPresentationFailure,
        engineCount: Int
    ) {
        autoRegionDiagnosticsSession?.updatePresentation {
            $0.presented = false
            $0.failureReason = reason
            $0.engineResultCount = engineCount
            if reason == .controllerTimeout {
                $0.engineCompletedBeforeControllerTimeout = false
            }
        }
    }

    private func recordAutoRegionInputPreparationFailure(
        _ reason: String,
        message: String,
        session: AutoRegionDiagnosticsSession?
    ) {
        session?.updateInput { $0.preparationFailure = reason }
        session?.setAnalysisOutcome(.inputPreparationFailed)
        session?.appendEvent(
            "inputPreparationFailed",
            message: message,
            sourceFile: "CaptureWindowController.swift",
            fields: ["reason": reason]
        )
    }

    private func recordAutoRegionDismissedToManual() {
        guard autoRegionDiagnosticsSession != nil else { return }
        autoRegionDiagnosticsSession?.updateInteraction {
            $0.switchedToManual = true
        }
        autoRegionDiagnosticsSession?.appendEvent(
            "candidateDismissedToManual",
            message: "用户点击空白处，退回手动框选",
            sourceFile: "CaptureWindowController.swift"
        )
        autoRegionDiagnosticsSession?.setInteractionOutcome(.candidateDismissedToManual)
        // 会话保留到手动完成或取消。
    }

    private func finishAutoRegionDiagnosticsIfNeeded(reason: AutoRegionInteractionOutcome) {
        guard let session = autoRegionDiagnosticsSession else { return }
        let existing = session.summarySnapshot.interactionOutcome
        let resolved = refinedInteractionOutcome(requested: reason, existing: existing)
        if resolved == .cancelled {
            session.updateInteraction { $0.cancelled = true }
        }
        prepareOutcomeOverlayIfNeeded()
        session.finish(interactionOutcome: resolved)
        clearAutoRegionDiagnosticsState(finishAsCancelled: false)
    }

    private func refinedInteractionOutcome(
        requested: AutoRegionInteractionOutcome,
        existing: AutoRegionInteractionOutcome?
    ) -> AutoRegionInteractionOutcome {
        if requested == .cancelled { return .cancelled }
        if existing == .candidateDismissedToManual, requested == .manualSelectionCompleted {
            return .manualSelectionCompleted
        }
        if requested == .noFurtherAction, let existing {
            return existing
        }
        return requested
    }

    private func clearAutoRegionDiagnosticsState(finishAsCancelled: Bool) {
        if finishAsCancelled, let session = autoRegionDiagnosticsSession {
            session.setInteractionOutcome(.cancelled)
            session.finish(interactionOutcome: .cancelled)
        }
        autoRegionDiagnosticsSession = nil
        autoRegionDiagnosticsAnalysisOffset = .zero
        autoRegionDiagnosticsAnalysisTargetSize = .zero
        autoRegionDiagnosticsImagePixelSize = .zero
        autoRegionDiagnosticsEngineLocalRects = []
        autoRegionDiagnosticsPresentedScreenRects = []
        autoRegionDiagnosticsOriginalCandidateRect = nil
        autoRegionDiagnosticsConfirmationSource = nil
        autoRegionDiagnosticsDidPresentCandidates = false
    }

    private func prepareOutcomeOverlayIfNeeded() {
        guard let session = autoRegionDiagnosticsSession else { return }
        let offset = autoRegionDiagnosticsAnalysisOffset
        let finalScreen = session.summarySnapshot.interaction.finalSelectionRect?.cgRect
            ?? selectionRect
        let finalLocal = finalScreen.map {
            CGRect(
                x: $0.minX - offset.x,
                y: $0.minY - offset.y,
                width: $0.width,
                height: $0.height
            )
        }
        let presentedLocal = autoRegionDiagnosticsPresentedScreenRects.map {
            CGRect(
                x: $0.minX - offset.x,
                y: $0.minY - offset.y,
                width: $0.width,
                height: $0.height
            )
        }
        let deltas = session.summarySnapshot.interaction.edgeDeltas ?? [:]
        session.setOutcomeOverlayModel(
            AutoRegionOverlayBuilder.outcomeModel(
                engineLocalRects: autoRegionDiagnosticsEngineLocalRects,
                presentedAnalysisLocalRects: presentedLocal,
                finalAnalysisLocalRect: finalLocal,
                edgeDeltas: deltas,
                analysisLogicalSize: autoRegionDiagnosticsAnalysisTargetSize,
                imagePixelSize: autoRegionDiagnosticsImagePixelSize
            )
        )
    }

    /// 选中候选后按来源决定进入可调整状态还是直接完成截屏。
    private func confirmAutoRegion(
        _ rect: CGRect,
        source: AutoRegionConfirmationSource,
        anchor: CGPoint
    ) {
        let candidateIndex = autoRegionCandidates.firstIndex(of: rect)
        autoRegionCandidates = []
        selectionRect = rect
        currentMouseLocation = anchor
        updateUI(showMagnifier: false)

        autoRegionDiagnosticsOriginalCandidateRect = rect
        autoRegionDiagnosticsConfirmationSource = source
        let action = AutoRegionConfirmationPolicy.action(for: source)
        autoRegionDiagnosticsSession?.updateInteraction { interaction in
            interaction.candidateIndex = candidateIndex
            interaction.originalCandidateRect = AutoRegionDiagRect(
                rect,
                space: .screenLocalLogicalBottomLeft
            )
            interaction.confirmationSource = source == .pointer ? "pointer" : "keyboardShortcut"
            interaction.confirmationAction = action == .adjustSelection ? "adjustSelection" : "completeCapture"
        }
        autoRegionDiagnosticsSession?.appendEvent(
            "candidateConfirmed",
            message: source == .pointer ? "鼠标确认候选" : "数字键确认候选",
            sourceFile: "CaptureWindowController.swift",
            fields: [
                "source": source == .pointer ? "pointer" : "keyboardShortcut",
                "index": candidateIndex.map(String.init) ?? "-"
            ]
        )

        switch action {
        case .adjustSelection:
            showToolbar(at: rect)
        case .completeCapture:
            captureAndUpload(rect: rect)
        }
    }

    private func recordFinalSelectionForDiagnostics(_ rect: CGRect, adjusted: Bool) {
        guard let session = autoRegionDiagnosticsSession else { return }
        var deltas: [String: Double] = [:]
        if let original = autoRegionDiagnosticsOriginalCandidateRect {
            deltas = [
                "minX": Double(rect.minX - original.minX),
                "maxX": Double(rect.maxX - original.maxX),
                "minY": Double(rect.minY - original.minY),
                "maxY": Double(rect.maxY - original.maxY)
            ]
        }
        session.updateInteraction { interaction in
            interaction.finalSelectionRect = AutoRegionDiagRect(
                rect,
                space: .screenLocalLogicalBottomLeft
            )
            interaction.edgeDeltas = deltas
            interaction.captureDispatched = true
        }
        session.appendEvent(
            "finalSelectionRecorded",
            message: adjusted ? "已记录调整后的最终选区" : "已记录最终选区",
            sourceFile: "CaptureWindowController.swift"
        )
        if adjusted {
            session.setInteractionOutcome(.candidateAdjustedAndCompleted)
        } else if autoRegionDiagnosticsConfirmationSource == .pointer {
            session.setInteractionOutcome(.candidatePointerConfirmed)
        }
        prepareOutcomeOverlayIfNeeded()
    }

    /// 用系统 SF Symbol 构造对角缩放光标，热点固定在图标中心。
    private static func makeDiagonalResizeCursor(symbolName: String) -> NSCursor {
        guard let symbol = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: "调整选区大小"
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        ) else {
            return .crosshair
        }

        let image = NSImage(size: NSSize(width: 24, height: 24))
        image.lockFocus()
        symbol.draw(
            in: NSRect(x: 4, y: 4, width: 16, height: 16),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }

    /// 将移动或八向缩放动作映射为对应 AppKit 光标。
    private func cursor(for action: CaptureSelectionAdjustmentAction) -> NSCursor {
        switch action {
        case .move:
            return selectionAdjustmentSession == nil ? .openHand : .closedHand
        case .resize(.left), .resize(.right):
            return .resizeLeftRight
        case .resize(.top), .resize(.bottom):
            return .resizeUpDown
        case .resize(.topLeft), .resize(.bottomRight):
            return topLeftBottomRightResizeCursor
        case .resize(.topRight), .resize(.bottomLeft):
            return topRightBottomLeftResizeCursor
        }
    }

    /// 从窗口列表选择包含鼠标锚点的源应用窗口，并转换到目标屏幕局部坐标。
    private func sourceWindowBoundsInTargetScreen(containing anchor: CGPoint) -> CGRect? {
        guard let pid = sourceApplication?.processIdentifier,
              let targetScreen else { return nil }
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        let screenFrame = targetScreen.frame
        let primaryHeight = NSScreen.screens.first(where: { Self.displayID(for: $0) == CGMainDisplayID() })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0

        return windows.lazy.compactMap { info -> CGRect? in
            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard ownerPID == pid, layer == 0, alpha > 0 else { return nil }
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzRect = CGRect(dictionaryRepresentation: bounds) else { return nil }

            let appKitRect = CGRect(
                x: quartzRect.minX,
                y: primaryHeight - quartzRect.maxY,
                width: quartzRect.width,
                height: quartzRect.height
            )
            let screenRect = appKitRect.intersection(screenFrame)
            guard !screenRect.isNull, screenRect.width >= 300, screenRect.height >= 240 else { return nil }
            return CGRect(
                x: screenRect.minX - screenFrame.minX,
                y: screenRect.minY - screenFrame.minY,
                width: screenRect.width,
                height: screenRect.height
            )
        }.first { $0.contains(anchor) }
    }

    /// 排除应用自身及无有效进程的前台项，记录截屏结束后可恢复焦点的源应用。
    private func resolvedSourceApplication(from frontmostApplication: NSRunningApplication?) -> NSRunningApplication? {
        let currentBundleIdentifier = Bundle.main.bundleIdentifier
        if let frontmostApplication,
           frontmostApplication.bundleIdentifier != currentBundleIdentifier {
            recentExternalApplication = frontmostApplication
            return frontmostApplication
        }

        if recentExternalApplication?.isTerminated == true {
            recentExternalApplication = nil
        }
        return recentExternalApplication
    }

    /// 在会话窗口关闭后重新激活原应用，不因取消或保存改变用户工作上下文。
    private func restoreFocus(to application: NSRunningApplication?) {
        guard let application,
              application.bundleIdentifier != Bundle.main.bundleIdentifier,
              !application.isTerminated else { return }
        application.activate(options: [.activateAllWindows])
    }

    /// legacy OCR/Vision 自动拾取仅在已验证窗口结构的浏览器 bundle identifier 上启用。
    private static func isSupportedBrowser(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return [
            "com.google.Chrome",
            "com.google.Chrome.canary",
            "com.microsoft.edgemac",
            "com.brave.Browser",
            "company.thebrowser.Browser",
            "org.chromium.Chromium",
            "com.operasoftware.Opera",
            "com.vivaldi.Vivaldi"
        ].contains(bundleIdentifier)
    }

    /// 从 NSScreen 的设备描述取出 ScreenCaptureKit/CGDisplay 使用的稳定显示器 ID。
    private static func displayID(for screen: NSScreen?) -> CGDirectDisplayID? {
        screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    // MARK: - Crop and Render Annotations

    /// 裁剪当前选区并执行准确 OCR，完成后将纯文本写入剪贴板。
    private func handleOCR() {
        guard let imageData = renderAndCropImage(rect: selectionRect),
              let image = NSImage(data: imageData) else { return }

        OCRManager.shared.recognizeText(in: image) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let text):
                    if text.isEmpty {
                        AppDelegate.shared?.showTransientStatusIcon(
                            "text.viewfinder",
                            description: "未识别到文字"
                        )
                    } else {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        AppDelegate.shared?.showTransientStatusIcon(
                            "doc.on.clipboard.fill",
                            description: "文字已复制"
                        )
                        self.cancelCapture()
                    }
                case .failure:
                    AppDelegate.shared?.showTransientStatusIcon(
                        "exclamationmark.triangle.fill",
                        description: "识别失败"
                    )
                }
            }
        }
    }

    /// 在截屏离开（上传 / 复制 / 下载）前写入最终选区、真实结果图与交互结局。
    private func finishAutoRegionDiagnosticsForCaptureLeave(
        rect: CGRect,
        resultImageData: Data?,
        action: CaptureLeaveAction
    ) {
        guard let session = autoRegionDiagnosticsSession else { return }
        if let resultImageData, !resultImageData.isEmpty {
            session.setFinalResultPNGData(resultImageData)
            session.appendEvent(
                "finalResultSaved",
                message: "已保存真实最终截图",
                sourceFile: "CaptureWindowController.swift",
                fields: ["bytes": "\(resultImageData.count)"]
            )
        }
        session.appendEvent(
            "captureDispatched",
            message: action.diagnosticsMessage,
            sourceFile: "CaptureWindowController.swift",
            fields: ["action": action.rawValue]
        )
        let original = autoRegionDiagnosticsOriginalCandidateRect
        let adjusted = original.map { $0 != rect } ?? false
        if autoRegionDiagnosticsConfirmationSource != nil {
            recordFinalSelectionForDiagnostics(rect, adjusted: adjusted)
            if adjusted {
                finishAutoRegionDiagnosticsIfNeeded(reason: .candidateAdjustedAndCompleted)
            } else if autoRegionDiagnosticsConfirmationSource == .keyboardShortcut {
                finishAutoRegionDiagnosticsIfNeeded(reason: .candidateKeyboardConfirmed)
            } else {
                finishAutoRegionDiagnosticsIfNeeded(reason: .candidatePointerConfirmed)
            }
        } else if autoRegionDiagnosticsDidPresentCandidates == false
                    || session.summarySnapshot.interactionOutcome
                    == .candidateDismissedToManual {
            session.updateInteraction {
                $0.finalSelectionRect = AutoRegionDiagRect(rect, space: .screenLocalLogicalBottomLeft)
                $0.captureDispatched = true
            }
            prepareOutcomeOverlayIfNeeded()
            finishAutoRegionDiagnosticsIfNeeded(reason: .manualSelectionCompleted)
        } else {
            session.updateInteraction {
                $0.finalSelectionRect = AutoRegionDiagRect(rect, space: .screenLocalLogicalBottomLeft)
                $0.captureDispatched = true
            }
            prepareOutcomeOverlayIfNeeded()
            finishAutoRegionDiagnosticsIfNeeded(reason: .manualSelectionCompleted)
        }
    }

    /// 渲染选区 PNG 后按区域截图类型提交上传；无有效图片时提示错误并取消会话。
    private func captureAndUpload(rect: CGRect) {
        guard let imageData = renderAndCropImage(rect: rect) else {
            AppDelegate.shared?.showTransientStatusIcon(
                "exclamationmark.triangle.fill",
                description: "截图区域无效"
            )
            cancelCapture()
            return
        }
        finishAutoRegionDiagnosticsForCaptureLeave(
            rect: rect,
            resultImageData: imageData,
            action: .upload
        )
        cancelCapture()
        UploadManager.shared.upload(imageData: imageData, type: "area")
    }

    /// 将当前选区渲染结果作为 PNG/NSImage 写入系统剪贴板。
    private func copyToClipboard() {
        guard let rect = selectionRect else { return }
        guard let imageData = renderAndCropImage(rect: rect),
              let image = NSImage(data: imageData) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        finishAutoRegionDiagnosticsForCaptureLeave(
            rect: rect,
            resultImageData: imageData,
            action: .copy
        )
        cancelCapture()
    }

    /// 将普通区域截图保存到用户 Downloads，文件名带时间戳以避免覆盖。
    private func downloadToDownloads() {
        guard let rect = selectionRect else { return }
        guard let imageData = renderAndCropImage(rect: rect) else { return }
        saveImageDataToDownloads(imageData, filenamePrefix: "Screenshot")
        finishAutoRegionDiagnosticsForCaptureLeave(
            rect: rect,
            resultImageData: imageData,
            action: .download
        )
        cancelCapture(restoreSourceApplication: false)
    }

    /// 以“不上传”策略收尾长截屏，再将全分辨率结果保存到 Downloads。
    private func downloadScrollCaptureToDownloads() {
        finalizeScrollCapture(policy: .download, dismissAfterSuccess: false)
    }

    /// 保存接受帧、解析位移和最终结果；诊断失败不阻止用户获得截图。
    private func saveScrollCaptureDiagnostics(
        frames: [CapturedFrame],
        result: NSImage,
        scale: CGFloat
    ) {
        scrollStitchQueue.async {
            do {
                _ = try ScrollCaptureDiagnosticsStore.saveRecent(
                    frames: frames,
                    result: result,
                    scale: scale
                )
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .scrollCaptureDiagnosticsChanged, object: nil)
                }
            } catch {
                print("保存长截屏诊断记录失败: \(error.localizedDescription)")
            }
        }
    }

    /// 直接写入用户 Downloads，以指定前缀和时间戳生成不易冲突的文件名并在 Finder 中选中。
    private func saveImageDataToDownloads(_ imageData: Data, filenamePrefix: String) {
        let downloadsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let filename = "\(filenamePrefix)_\(dateFormatter.string(from: Date())).png"
        let fileURL = downloadsURL.appendingPathComponent(filename)

        do {
            try FileManager.default.createDirectory(at: downloadsURL, withIntermediateDirectories: true)
            try imageData.write(to: fileURL)
            let content = UNMutableNotificationContent()
            content.title = "下载成功"
            content.body = "截图已保存为 \(filename)"
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
            NSWorkspace.shared.selectFile(fileURL.path, inFileViewerRootedAtPath: downloadsURL.path)
        } catch {
            let content = UNMutableNotificationContent()
            content.title = "下载失败"
            content.body = "保存截图时出错: \(error.localizedDescription)"
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    /// 从锁定的完整屏幕截图按逻辑选区裁出物理像素区域并编码 PNG。
    private func renderAndCropImage(rect: CGRect?) -> Data? {
        let screenFrame = targetScreenFrame
        guard let rect = rect,
              let fullImage = screenImage,
              screenFrame.width > 0,
              let cgImage = fullImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let croppedCGImage = CaptureGeometry.croppedImage(
                from: cgImage,
                selectionRect: rect,
                screenFrame: screenFrame
              ) else { return nil }

        return NSBitmapImageRep(cgImage: croppedCGImage).representation(using: .png, properties: [:])
    }



}

// MARK: - 滚动模式指示器视图
struct ScrollModeIndicatorView: View {
    var onFinish: () -> Void
    var onDownload: () -> Void
    var onCancel: () -> Void

    @State private var hoveredType: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            AnnotationActionButton(imageName: "arrow.down.circle", label: "下载", isHovered: hoveredType == "download") {
                onDownload()
            }
            .onHover { isHovering in hoveredType = isHovering ? "download" : nil }

            Divider().frame(height: 20).padding(.horizontal, 4)

            AnnotationActionButton(imageName: "xmark.circle", label: "取消", isHovered: hoveredType == "cancel") {
                onCancel()
            }
            .onHover { isHovering in hoveredType = isHovering ? "cancel" : nil }

            AnnotationActionButton(imageName: "checkmark.circle.fill", label: "完成", color: CaptureSelectionStyle.borderColor, isHovered: hoveredType == "complete") {
                onFinish()
            }
            .onHover { isHovering in hoveredType = isHovering ? "complete" : nil }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                Color.white.opacity(0.62)
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.black.opacity(0.22), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.24), radius: 12, x: 0, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("滚动截屏操作"))
    }
}
