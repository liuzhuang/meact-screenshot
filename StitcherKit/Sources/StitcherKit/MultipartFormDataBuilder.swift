import Foundation

/// 按上传接口固定协议编码 `image`、`type`、`timestamp` 三个 multipart 字段，并显式保留 CRLF 边界。
public enum MultipartFormDataBuilder {
    /// 生成完整 multipart 请求体；时间戳单位为毫秒，图片内容按 PNG 声明。
    public static func screenshotUploadBody(
        imageData: Data,
        type: String,
        timestampMilliseconds: Int,
        filename: String,
        boundary: String
    ) -> Data {
        var body = Data()
        append("--\(boundary)\r\n", to: &body)
        append("Content-Disposition: form-data; name=\"image\"; filename=\"\(filename)\"\r\n", to: &body)
        append("Content-Type: image/png\r\n\r\n", to: &body)
        body.append(imageData)
        append("\r\n", to: &body)

        append("--\(boundary)\r\n", to: &body)
        append("Content-Disposition: form-data; name=\"type\"\r\n\r\n", to: &body)
        append("\(type)\r\n", to: &body)

        append("--\(boundary)\r\n", to: &body)
        append("Content-Disposition: form-data; name=\"timestamp\"\r\n\r\n", to: &body)
        append("\(timestampMilliseconds)\r\n", to: &body)

        append("--\(boundary)--\r\n", to: &body)
        return body
    }

    /// 以 UTF-8 追加协议头和文本字段，二进制图片则由调用方直接追加。
    private static func append(_ string: String, to data: inout Data) {
        data.append(contentsOf: string.utf8)
    }
}
