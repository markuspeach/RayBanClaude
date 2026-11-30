import AVFoundation
import CoreTransferable
import UniformTypeIdentifiers

/// A video picked in Photos, copied into the app's temporary folder (the picker's own copy disappears).
struct PickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedVideo(url: copy)
        }
    }
}

enum VideoError: LocalizedError {
    case tooLong(minutes: Int)
    case exportFailed(String?)
    case tooLarge(megabytes: Int)

    var errorDescription: String? {
        switch self {
        case .tooLong(let minutes): return "The video is too long – at most \(minutes) minutes"
        case .exportFailed(let reason): return "The video could not be prepared" + (reason.map { " (\($0))" } ?? "")
        case .tooLarge(let megabytes): return "The video is still too large after compression (max. \(megabytes) MB) – try a shorter clip"
        }
    }
}

/// Shrinks a video to 720p MP4 before it goes to the PC: smaller upload (also over mobile data / Tailscale),
/// and 720p frames are plenty for a website. The limits match the channel server (`MAX_VIDEO_MB`).
enum VideoCompressor {
    static let maxDurationMinutes = 10
    static let maxMegabytes = 150
    private static let secondsPerMinute = 60.0
    private static let bytesPerMegabyte = 1_048_576

    static func compress(_ source: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        guard duration.seconds <= Double(maxDurationMinutes) * secondsPerMinute else {
            throw VideoError.tooLong(minutes: maxDurationMinutes)
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            throw VideoError.exportFailed(nil)
        }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("video-\(UUID().uuidString).mp4")
        session.shouldOptimizeForNetworkUse = true

        if #available(iOS 18, *) {
            try await session.export(to: output, as: .mp4)
        } else {
            session.outputURL = output
            session.outputFileType = .mp4
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
            guard session.status == .completed else {
                try? FileManager.default.removeItem(at: output)
                throw VideoError.exportFailed(session.error?.localizedDescription)
            }
        }

        let bytes = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int) ?? 0
        guard bytes <= maxMegabytes * bytesPerMegabyte else {
            try? FileManager.default.removeItem(at: output)
            throw VideoError.tooLarge(megabytes: maxMegabytes)
        }
        return output
    }
}
