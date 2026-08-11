import AppKit
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit
import StitcherKit

/// 区域限定的 `SCStream`：仅把状态为 `complete` 的帧复制成独立 CGImage，并按单调时钟限制发布频率。
final class ScrollCaptureStreamSource: NSObject {
    private let sampleQueue = DispatchQueue(
        label: "dev.meact.MeactShotNote.scroll-stream",
        qos: .userInteractive
    )
    private let minimumPublishInterval: TimeInterval
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    private var stream: SCStream?
    private var lastPublishedAt: TimeInterval = 0
    private var nextSequenceNumber = 0
    private var onFrame: ((ScrollStreamFrame) -> Void)?
    private var onFailure: ((Error) -> Void)?

    init(maximumFrameRate: Int = 30) {
        minimumPublishInterval = 1.0 / Double(max(1, maximumFrameRate))
        super.init()
    }

    /// 重置旧流后注册 screen output 并启动区域采集；完整帧与失败分别通过独立闭包发布。
    func start(
        context: ScreenCapture.AreaCaptureContext,
        frameHandler: @escaping (ScrollStreamFrame) -> Void,
        failureHandler: @escaping (Error) -> Void
    ) async throws {
        stop()
        onFrame = frameHandler
        onFailure = failureHandler
        lastPublishedAt = 0
        nextSequenceNumber = 0

        let configuration = ScreenCapture.makeStreamConfiguration(from: context, maximumFrameRate: 30)
        let stream = SCStream(filter: context.contentFilter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        self.stream = stream
        try await stream.startCapture()
    }

    /// 立即断开回调状态，再尽力移除 output 并异步停止底层 SCStream。
    func stop() {
        let activeStream = stream
        stream = nil
        onFrame = nil
        onFailure = nil
        lastPublishedAt = 0
        nextSequenceNumber = 0

        guard let activeStream else { return }
        do {
            try activeStream.removeStreamOutput(self, type: .screen)
        } catch {
            // 移除输出失败不阻断清理，仍继续异步停止底层采集流。
        }
        Task.detached(priority: .userInitiated) {
            do {
                try await activeStream.stopCapture()
            } catch {
                // 流可能尚未完成启动，停止失败不应掩盖调用方主动结束会话。
            }
        }
    }
}

extension ScrollCaptureStreamSource: SCStreamOutput {
    /// 丢弃非 screen、非 complete 和限速窗口内的 sample，将有效 IOSurface 复制为独立 CGImage。
    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        autoreleasepool {
            guard type == .screen, sampleBuffer.isValid else { return }
            guard let pixelBuffer = sampleBuffer.imageBuffer else { return }

            if let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
            ) as? [[SCStreamFrameInfo: Any]],
               let statusRaw = attachments.first?[.status] as? Int,
               let status = SCFrameStatus(rawValue: statusRaw),
               status != .complete {
                return
            }

            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastPublishedAt >= minimumPublishInterval else { return }

            let imageRect = CGRect(
                x: 0,
                y: 0,
                width: CVPixelBufferGetWidth(pixelBuffer),
                height: CVPixelBufferGetHeight(pixelBuffer)
            )
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            guard let cgImage = ciContext.createCGImage(ciImage, from: imageRect) else { return }

            lastPublishedAt = now
            nextSequenceNumber += 1
            let frame = ScrollStreamFrame(
                sequenceNumber: nextSequenceNumber,
                image: cgImage,
                capturedAt: now
            )
            DispatchQueue.main.async { [weak self] in
                self?.onFrame?(frame)
            }
        }
    }
}

extension ScrollCaptureStreamSource: SCStreamDelegate {
    /// 将 ScreenCaptureKit 异常停止切回主线程通知会话控制器。
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onFailure?(error)
        }
    }
}
