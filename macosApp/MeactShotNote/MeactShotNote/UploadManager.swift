import Foundation
import StitcherKit
import UserNotifications

/// 将 PNG 按服务约定异步 POST；响应体保持不透明，仅按网络错误和 HTTP 状态记录结果。
class UploadManager {
    static let shared = UploadManager()

    private init() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// 校验持久上传地址、构造 multipart POST，并把网络结果映射为通知和菜单栏反馈。
    func upload(imageData: Data, type: String) {
        let uploadUrl = UserDefaults.standard.string(forKey: "uploadUrl")
        let url = uploadUrl.flatMap(URL.init(string:))
        let diagnosticsID = beginDiagnostics(
            type: type,
            byteCount: imageData.count,
            endpoint: url
        )

        guard let uploadUrl, !uploadUrl.isEmpty else {
            completeDiagnostics(
                id: diagnosticsID,
                status: .failed,
                error: diagnosticsError(
                    domain: "MeactShotNote.Upload.Configuration",
                    code: 1,
                    description: "未配置上传服务地址"
                )
            )
            showNotification(title: "未上传", message: "请先配置上传服务地址")
            return
        }

        guard let url else {
            completeDiagnostics(
                id: diagnosticsID,
                status: .failed,
                error: diagnosticsError(
                    domain: "MeactShotNote.Upload.Configuration",
                    code: 2,
                    description: "上传服务地址无效"
                )
            )
            showNotification(title: "上传失败", message: "上传服务地址无效")
            return
        }

        showNotification(title: "上传中", message: "正在上传截图")
        AppDelegate.shared?.showTransientStatusIcon(
            "arrow.triangle.2.circlepath",
            description: "正在上传截图",
            duration: 1.2
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let filename = "screenshot_\(formatter.string(from: Date())).png"
        request.httpBody = MultipartFormDataBuilder.screenshotUploadBody(
            imageData: imageData,
            type: type,
            timestampMilliseconds: Int(Date().timeIntervalSince1970 * 1000),
            filename: filename,
            boundary: boundary
        )

        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            let httpResponse = response as? HTTPURLResponse

            DispatchQueue.main.async {
                if let error {
                    let diagnosticsError = self?.sanitizedDiagnosticsError(error, endpoint: url)
                    self?.completeDiagnostics(
                        id: diagnosticsID,
                        status: .failed,
                        httpStatus: httpResponse?.statusCode,
                        error: diagnosticsError
                    )
                    AppDelegate.shared?.showTransientStatusIcon(
                        "exclamationmark.triangle.fill",
                        description: "上传失败"
                    )
                    self?.showNotification(
                        title: "上传失败",
                        message: diagnosticsError?.localizedDescription ?? "网络请求失败"
                    )
                    return
                }

                guard let httpResponse,
                      (200...299).contains(httpResponse.statusCode) else {
                    AppDelegate.shared?.showTransientStatusIcon(
                        "exclamationmark.triangle.fill",
                        description: "上传失败"
                    )
                    let status = httpResponse?.statusCode
                    let message = status.map { "状态码: \($0)" } ?? "服务没有返回成功状态"
                    self?.completeDiagnostics(
                        id: diagnosticsID,
                        status: .failed,
                        httpStatus: status,
                        error: self?.diagnosticsError(
                            domain: "MeactShotNote.Upload.HTTP",
                            code: status ?? -1,
                            description: message
                        )
                    )
                    self?.showNotification(title: "上传失败", message: message)
                    return
                }

                self?.completeDiagnostics(
                    id: diagnosticsID,
                    status: .succeeded,
                    httpStatus: httpResponse.statusCode
                )
                AppDelegate.shared?.showTransientStatusIcon(
                    "checkmark.circle.fill",
                    description: "图片已发送"
                )
                self?.showNotification(
                    title: "图片已发送",
                    message: "截图已发送到服务器"
                )
            }
        }.resume()
    }

    /// 先写入 uploading 记录；日志故障不得阻断截图上传。
    private func beginDiagnostics(type: String, byteCount: Int, endpoint: URL?) -> UUID? {
        do {
            let record = try UploadDiagnosticsStore.begin(
                type: type,
                byteCount: byteCount,
                endpoint: endpoint
            )
            notifyDiagnosticsChanged()
            return record.id
        } catch {
            print("保存上传开始记录失败: \(error.localizedDescription)")
            return nil
        }
    }

    /// 用最终请求结果更新同一条记录，不保存请求正文、响应正文或完整 URL。
    private func completeDiagnostics(
        id: UUID?,
        status: UploadDiagnosticStatus,
        httpStatus: Int? = nil,
        error: NSError? = nil
    ) {
        guard let id else { return }
        do {
            _ = try UploadDiagnosticsStore.complete(
                id: id,
                status: status,
                httpStatus: httpStatus,
                error: error
            )
            notifyDiagnosticsChanged()
        } catch {
            print("保存上传结果记录失败: \(error.localizedDescription)")
        }
    }

    private func notifyDiagnosticsChanged() {
        NotificationCenter.default.post(name: .uploadDiagnosticsChanged, object: nil)
    }

    private func diagnosticsError(domain: String, code: Int, description: String) -> NSError {
        NSError(
            domain: domain,
            code: code,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }

    /// URLSession 的错误文案偶尔会带请求 URL；写盘前替换完整地址和路径中的 API Key。
    private func sanitizedDiagnosticsError(_ error: Error, endpoint: URL) -> NSError {
        let source = error as NSError
        var description = source.localizedDescription
        for sensitiveValue in [endpoint.absoluteString, endpoint.path] where !sensitiveValue.isEmpty {
            description = description.replacingOccurrences(of: sensitiveValue, with: "<redacted>")
        }
        return diagnosticsError(domain: source.domain, code: source.code, description: description)
    }

    /// 在主线程投递本地通知，使网络回调不会直接触碰 UI 相关 API。
    private func showNotification(title: String, message: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request)
    }
}
