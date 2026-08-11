import Cocoa
import CoreMedia
import ScreenCaptureKit

/// ScreenCaptureKit 适配层；每次区域采集都以指定显示器构造 filter，并显式锁定逻辑区域、输出像素和倍率。
class ScreenCapture {
    static let shared = ScreenCapture()
    private static let didRequestScreenCaptureAccessKey = "didRequestScreenCaptureAccess"

    /// 静态截图与长截屏流共用的冻结上下文，避免采集中途主屏或倍率变化造成帧尺寸漂移。
    struct AreaCaptureContext {
        let contentFilter: SCContentFilter
        let sourceRect: CGRect
        let outputWidth: Int
        let outputHeight: Int
        let logicalSize: CGSize
        let scale: CGFloat
    }

    private init() {}

    /// 将逻辑点长度按锁定倍率四舍五入为至少一个输出像素。
    private func scaledPixelLength(_ length: CGFloat, scale: CGFloat) -> Int {
        max(1, Int(round(length * scale)))
    }

    /// 区分首次系统提示与已提示后的拒绝，供菜单栏展示不同反馈而不是反复请求权限。
    func checkAndRequestPermission(completion: @escaping (ScreenCapturePermissionStatus) -> Void) {
        DispatchQueue.main.async {
            if CGPreflightScreenCaptureAccess() {
                completion(.granted)
                return
            }

            let defaults = UserDefaults.standard
            guard defaults.bool(forKey: Self.didRequestScreenCaptureAccessKey) else {
                defaults.set(true, forKey: Self.didRequestScreenCaptureAccessKey)
                let granted = CGRequestScreenCaptureAccess()
                completion(granted || CGPreflightScreenCaptureAccess() ? .granted : .prompted)
                return
            }

            completion(.denied)
        }
    }

    /// 截取指定显示器完整画面并返回 PNG；未指定 ID 时使用可用显示器回退。
    func captureFullScreen(scale: CGFloat, displayID: CGDirectDisplayID? = nil, completion: @escaping (Result<Data, Error>) -> Void) {
        captureWithScreenCaptureKit(rect: nil, scale: scale, displayID: displayID, completion: completion)
    }

    /// 截取显示器局部逻辑矩形，可排除应用浮层窗口并按目标倍率输出 PNG。
    func captureArea(rect: CGRect, scale: CGFloat, displayID: CGDirectDisplayID? = nil, excludingWindowIDs: [CGWindowID] = [], completion: @escaping (Result<Data, Error>) -> Void) {
        captureWithScreenCaptureKit(rect: rect, scale: scale, displayID: displayID, excludingWindowIDs: excludingWindowIDs, completion: completion)
    }

    /// 将 AppKit 显示器内的左下原点选区转换成 ScreenCaptureKit 的显示器左上原点 `sourceRect`。
    func prepareAreaCaptureContext(
        rect: CGRect,
        scale: CGFloat,
        displayID: CGDirectDisplayID?,
        excludingWindowIDs: [CGWindowID]
    ) async throws -> AreaCaptureContext {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        let display: SCDisplay
        if let targetID = displayID,
           let match = content.displays.first(where: { $0.displayID == targetID }) {
            display = match
        } else {
            guard let fallback = content.displays.first else {
                throw ScreenCaptureError.noDisplay
            }
            display = fallback
        }

        let excludedWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        return AreaCaptureContext(
            contentFilter: filter,
            sourceRect: rect,
            outputWidth: scaledPixelLength(rect.width, scale: scale),
            outputHeight: scaledPixelLength(rect.height, scale: scale),
            logicalSize: rect.size,
            scale: scale
        )
    }

    /// 从冻结区域上下文创建长截屏流配置，保持 sourceRect、输出像素和帧率一致。
    static func makeStreamConfiguration(
        from context: AreaCaptureContext,
        maximumFrameRate: Int = 30
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = context.outputWidth
        configuration.height = context.outputHeight
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.sourceRect = context.sourceRect
        configuration.scalesToFit = true
        configuration.queueDepth = 3
        configuration.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, maximumFrameRate))
        )
        return configuration
    }

    /// 使用已有冻结上下文获取单张 CGImage，供长截屏首帧和流不可用兜底使用。
    func captureAreaImage(
        context: AreaCaptureContext,
        completion: @escaping (Result<NSImage, Error>) -> Void
    ) {
        Task {
            do {
                let configuration = SCStreamConfiguration()
                configuration.scalesToFit = true
                configuration.sourceRect = context.sourceRect
                configuration.width = context.outputWidth
                configuration.height = context.outputHeight
                configuration.pixelFormat = kCVPixelFormatType_32BGRA
                configuration.showsCursor = false

                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: context.contentFilter,
                    configuration: configuration
                )
                let nsImage = NSImage(cgImage: image, size: context.logicalSize)
                DispatchQueue.main.async {
                    completion(.success(nsImage))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    /// 构造一次性过滤器和配置执行静态截屏，并保证完成回调回到主线程。
    private func captureWithScreenCaptureKit(rect: CGRect?, scale: CGFloat, displayID: CGDirectDisplayID? = nil, excludingWindowIDs: [CGWindowID] = [], completion: @escaping (Result<Data, Error>) -> Void) {
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

                let display: SCDisplay
                if let targetID = displayID,
                   let match = content.displays.first(where: { $0.displayID == targetID }) {
                    display = match
                } else {
                    guard let fallback = content.displays.first else {
                        DispatchQueue.main.async { completion(.failure(ScreenCaptureError.noDisplay)) }
                        return
                    }
                    display = fallback
                }

                let excludedWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
                let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
                let config = SCStreamConfiguration()
                config.scalesToFit = true

                if let rect {
                    config.sourceRect = rect
                    config.width = scaledPixelLength(rect.width, scale: scale)
                    config.height = scaledPixelLength(rect.height, scale: scale)
                } else {
                    config.width = scaledPixelLength(CGFloat(display.width), scale: scale)
                    config.height = scaledPixelLength(CGFloat(display.height), scale: scale)
                }

                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = false

                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                )

                let finalSize = rect?.size ?? NSSize(width: display.width, height: display.height)
                let nsImage = NSImage(cgImage: image, size: finalSize)

                DispatchQueue.main.async {
                    if let pngData = nsImage.pngData() {
                        completion(.success(pngData))
                    } else {
                        completion(.failure(ScreenCaptureError.conversionFailed))
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}

enum ScreenCapturePermissionStatus {
    case granted
    case prompted
    case denied
}

extension NSImage {
    /// 选取最佳位图 representation 并编码 PNG，避免依赖 NSImage 的逻辑尺寸。
    func pngData() -> Data? {
        guard let tiffData = tiffRepresentation,
              let bitmapRep = NSBitmapImageRep(data: tiffData) else {
            return nil
        }
        return bitmapRep.representation(using: .png, properties: [:])
    }
}

enum ScreenCaptureError: Error, LocalizedError {
    case noDisplay
    case conversionFailed
    case streamUnavailable

    var errorDescription: String? {
        switch self {
        case .noDisplay:
            return "未找到可用的显示器"
        case .conversionFailed:
            return "图片转换失败"
        case .streamUnavailable:
            return "滚动截屏视频流不可用"
        }
    }
}
