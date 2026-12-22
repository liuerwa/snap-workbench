import AppKit
import Vision

/// Vision runs entirely on this Mac. Image conversion stays on the main actor;
/// recognition runs on a worker task rather than blocking window interaction.
enum OCRService {
    static func recognize(image: NSImage, preferQR: Bool = true, joinLines: Bool = false) async throws -> String {
        try Task.checkCancellation()
        guard let cgImage = await MainActor.run(body: { image.bitmapCGImage }) else {
            throw AppError.message("无法读取图片，不能识别文字。")
        }
        let task = Task.detached(priority: .userInitiated) { () throws -> String in
            try Task.checkCancellation()
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                if preferQR {
                    let barcode = VNDetectBarcodesRequest()
                    barcode.symbologies = [.qr]
                    try handler.perform([barcode])
                    let codes = barcode.results?.compactMap(\.payloadStringValue).filter { !$0.isEmpty } ?? []
                    if !codes.isEmpty { return codes.joined(separator: "\n") }
                    try Task.checkCancellation()
                }
                try handler.perform([request])
            } catch {
                try Task.checkCancellation()
                throw AppError.message("文字识别失败：\(error.localizedDescription)")
            }
            try Task.checkCancellation()
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: joinLines ? " " : "\n")
        }
        return try await withTaskCancellationHandler {
            let text = try await task.value
            try Task.checkCancellation()
            return text
        } onCancel: {
            task.cancel()
        }
    }
}
