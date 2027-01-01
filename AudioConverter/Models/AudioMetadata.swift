import Foundation

enum SourceMediaKind: String, Codable, Hashable, Sendable {
    case audio
    case rawPCM
    case video

    var displayName: String {
        switch self {
        case .audio: return String(localized: "音频")
        case .rawPCM: return String(localized: "裸 PCM")
        case .video: return String(localized: "视频/录屏")
        }
    }
}

struct AudioMetadata: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let fileURL: URL
    let fileName: String
    let fileSizeBytes: Int64
    let durationSeconds: TimeInterval
    let sourceFormatDescription: String
    let mediaKind: SourceMediaKind
    let sampleRate: Double
    let channelCount: Int
    let bitDepth: Int?
    let bitRate: Double?
    let totalFrames: Int64?

    init(
        id: UUID = UUID(),
        fileURL: URL,
        fileName: String,
        fileSizeBytes: Int64,
        durationSeconds: TimeInterval,
        sourceFormatDescription: String,
        mediaKind: SourceMediaKind,
        sampleRate: Double,
        channelCount: Int,
        bitDepth: Int? = nil,
        bitRate: Double? = nil,
        totalFrames: Int64? = nil
    ) {
        self.id = id
        self.fileURL = fileURL
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.durationSeconds = durationSeconds
        self.sourceFormatDescription = sourceFormatDescription
        self.mediaKind = mediaKind
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.bitDepth = bitDepth
        self.bitRate = bitRate
        self.totalFrames = totalFrames
    }

    var formattedDuration: String {
        let clamped = max(0, durationSeconds.isFinite ? durationSeconds : 0)
        let totalSeconds = Int(clamped.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var formattedFileSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, fileSizeBytes))
    }

    var formattedSampleRate: String {
        guard sampleRate.isFinite, sampleRate > 0 else {
            return String(localized: "未知")
        }
        let kHz = sampleRate / 1000.0
        if abs(kHz.rounded() - kHz) < 0.001 {
            return String(format: "%.0f kHz", kHz)
        } else if abs((kHz * 10).rounded() - (kHz * 10)) < 0.001 {
            return String(format: "%.1f kHz", kHz)
        } else {
            return String(format: "%.2f kHz", kHz)
        }
    }

    var formattedChannels: String {
        switch channelCount {
        case 1: return String(localized: "单声道")
        case 2: return String(localized: "立体声")
        case let count where count > 2: return String(localized: "\(count) 声道")
        default: return String(localized: "未知")
        }
    }

    var summaryLine: String {
        var parts: [String] = [
            sourceFormatDescription,
            formattedSampleRate,
            formattedChannels
        ]
        if let bitDepth, bitDepth > 0 {
            parts.append("\(bitDepth)-bit")
        }
        parts.append(formattedDuration)
        parts.append(formattedFileSize)
        return parts.joined(separator: " · ")
    }
}

struct ConversionRecord: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let createdAt: Date
    let sourceFileName: String
    let outputURL: URL
    let outputFileName: String
    let outputFileSizeBytes: Int64
    let durationSeconds: TimeInterval
    let spec: AudioConversionSpec

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        sourceFileName: String,
        outputURL: URL,
        outputFileName: String,
        outputFileSizeBytes: Int64,
        durationSeconds: TimeInterval,
        spec: AudioConversionSpec
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sourceFileName = sourceFileName
        self.outputURL = outputURL
        self.outputFileName = outputFileName
        self.outputFileSizeBytes = outputFileSizeBytes
        self.durationSeconds = durationSeconds
        self.spec = spec
    }
}

struct ConversionProgress: Hashable, Sendable {
    enum Stage: String, Sendable {
        case preparing
        case converting
        case flushing
        case finalizing
    }

    let fractionCompleted: Double
    let processedFrames: Int64
    let totalFrames: Int64?
    let stage: Stage

    init(
        fractionCompleted: Double,
        processedFrames: Int64,
        totalFrames: Int64? = nil,
        stage: Stage
    ) {
        if fractionCompleted.isFinite {
            self.fractionCompleted = min(max(fractionCompleted, 0.0), 1.0)
        } else {
            self.fractionCompleted = 0.0
        }
        self.processedFrames = max(0, processedFrames)
        self.totalFrames = totalFrames.map { max(0, $0) }
        self.stage = stage
    }
}
