import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum OutputAudioFormat: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case wav
    case m4a
    case caf
    case pcm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wav: return "WAV"
        case .m4a: return "M4A (AAC)"
        case .caf: return "CAF"
        case .pcm: return "PCM"
        }
    }

    var fileExtension: String {
        rawValue
    }

    var utType: UTType {
        switch self {
        case .wav: return .wav
        case .m4a: return .mpeg4Audio
        case .caf: return UTType(filenameExtension: "caf") ?? .audio
        case .pcm: return UTType(filenameExtension: "pcm") ?? .data
        }
    }

    /// 裸 PCM 无容器头，通过 FileHandle 直接写入原始采样字节流
    var avAudioFileType: AudioFileTypeID? {
        switch self {
        case .wav: return kAudioFileWAVEType
        case .m4a: return kAudioFileM4AType
        case .caf: return kAudioFileCAFType
        case .pcm: return nil
        }
    }

    var supportsBitDepthSelection: Bool {
        switch self {
        case .wav, .caf, .pcm: return true
        case .m4a: return false
        }
    }

    var isLossless: Bool {
        switch self {
        case .wav, .caf, .pcm: return true
        case .m4a: return false
        }
    }

    var isRawPCM: Bool {
        self == .pcm
    }
}

enum AudioSampleRate: Double, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case hz8000 = 8_000
    case hz16000 = 16_000
    case hz22050 = 22_050
    case hz24000 = 24_000
    case hz32000 = 32_000
    case hz44100 = 44_100
    case hz48000 = 48_000

    var id: Double { rawValue }

    var displayName: String {
        switch self {
        case .hz8000: return "8 kHz"
        case .hz16000: return "16 kHz"
        case .hz22050: return "22.05 kHz"
        case .hz24000: return "24 kHz"
        case .hz32000: return "32 kHz"
        case .hz44100: return "44.1 kHz"
        case .hz48000: return "48 kHz"
        }
    }

    static func nearest(to rate: Double) -> AudioSampleRate {
        guard rate.isFinite, rate > 0 else {
            return .hz44100
        }
        return allCases.min(by: { abs($0.rawValue - rate) < abs($1.rawValue - rate) }) ?? .hz44100
    }
}

enum AudioChannelLayout: Int, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case mono = 1
    case stereo = 2

    var id: Int { rawValue }

    var channelCount: AVAudioChannelCount {
        AVAudioChannelCount(rawValue)
    }

    var displayName: String {
        switch self {
        case .mono: return String(localized: "单声道")
        case .stereo: return String(localized: "立体声")
        }
    }
}

enum AudioBitDepth: Int, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case int16 = 16
    case float32 = 32

    var id: Int { rawValue }

    var bytesPerSample: Int {
        rawValue / 8
    }

    var commonFormat: AVAudioCommonFormat {
        switch self {
        case .int16: return .pcmFormatInt16
        case .float32: return .pcmFormatFloat32
        }
    }

    var isFloat: Bool {
        self == .float32
    }

    var displayName: String {
        switch self {
        case .int16: return "16-bit PCM"
        case .float32: return "32-bit Float"
        }
    }
}

enum PCMByteOrder: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case littleEndian
    case bigEndian

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .littleEndian: return String(localized: "小端序 (LE)")
        case .bigEndian: return String(localized: "大端序 (BE)")
        }
    }
}

struct PCMSourceSpec: Codable, Hashable, Sendable {
    var sampleRate: AudioSampleRate
    var channels: AudioChannelLayout
    var bitDepth: AudioBitDepth
    var byteOrder: PCMByteOrder
    var isInterleaved: Bool

    init(
        sampleRate: AudioSampleRate = .hz44100,
        channels: AudioChannelLayout = .stereo,
        bitDepth: AudioBitDepth = .int16,
        byteOrder: PCMByteOrder = .littleEndian,
        isInterleaved: Bool = true
    ) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitDepth = bitDepth
        self.byteOrder = byteOrder
        self.isInterleaved = isInterleaved
    }

    var bytesPerFrame: Int {
        bitDepth.bytesPerSample * channels.rawValue
    }

    func makeAVAudioFormat() throws -> AVAudioFormat {
        let bytesPerSample = UInt32(bitDepth.bytesPerSample)
        let channelCount = UInt32(channels.rawValue)

        var flags: AudioFormatFlags = kAudioFormatFlagIsPacked
        if bitDepth.isFloat {
            flags |= kAudioFormatFlagIsFloat
        } else {
            flags |= kAudioFormatFlagIsSignedInteger
        }
        if byteOrder == .bigEndian {
            flags |= kAudioFormatFlagIsBigEndian
        }
        if !isInterleaved {
            flags |= kAudioFormatFlagIsNonInterleaved
        }

        let bytesPerFrame = isInterleaved ? bytesPerSample * channelCount : bytesPerSample
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate.rawValue,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channelCount,
            mBitsPerChannel: UInt32(bitDepth.rawValue),
            mReserved: 0
        )

        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            throw ConversionError.invalidFormatConfiguration(
                detail: "无法构造裸 PCM 源格式（\(sampleRate.displayName), \(channels.displayName), \(bitDepth.displayName), \(byteOrder.displayName)）。"
            )
        }
        return format
    }
}

struct AudioConversionSpec: Codable, Hashable, Sendable {
    var outputFormat: OutputAudioFormat
    var sampleRate: AudioSampleRate
    var channels: AudioChannelLayout
    var bitDepth: AudioBitDepth
    var aacBitRate: Int
    var pcmByteOrder: PCMByteOrder

    init(
        outputFormat: OutputAudioFormat = .wav,
        sampleRate: AudioSampleRate = .hz44100,
        channels: AudioChannelLayout = .stereo,
        bitDepth: AudioBitDepth = .int16,
        aacBitRate: Int = AppConstants.defaultAACBitRate,
        pcmByteOrder: PCMByteOrder = .littleEndian
    ) {
        self.outputFormat = outputFormat
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitDepth = bitDepth
        self.aacBitRate = aacBitRate
        self.pcmByteOrder = pcmByteOrder
    }

    /// 将 AAC 码率安全钳位到 CoreAudio 针对当前采样率与声道数支持的范围
    var effectiveAACBitRate: Int {
        let minBitRate: Int
        let maxBitRate: Int

        switch channels {
        case .mono:
            minBitRate = 16_000
            switch sampleRate {
            case .hz8000: maxBitRate = 32_000
            case .hz16000: maxBitRate = 64_000
            case .hz22050, .hz24000: maxBitRate = 96_000
            case .hz32000, .hz44100, .hz48000: maxBitRate = 192_000
            }
        case .stereo:
            minBitRate = 32_000
            switch sampleRate {
            case .hz8000: maxBitRate = 64_000
            case .hz16000: maxBitRate = 128_000
            case .hz22050, .hz24000: maxBitRate = 192_000
            case .hz32000, .hz44100, .hz48000: maxBitRate = 320_000
            }
        }

        return min(max(aacBitRate, minBitRate), maxBitRate)
    }

    func validate() throws {
        guard sampleRate.rawValue.isFinite, sampleRate.rawValue > 0 else {
            throw ConversionError.invalidFormatConfiguration(detail: "采样率必须大于 0。")
        }
        guard (1...2).contains(channels.rawValue) else {
            throw ConversionError.invalidFormatConfiguration(detail: "仅支持单声道或立体声输出。")
        }
        if outputFormat == .m4a && aacBitRate <= 0 {
            throw ConversionError.invalidFormatConfiguration(detail: "AAC 编码码率必须大于 0。")
        }
    }

    func makeTargetPCMFormat() throws -> AVAudioFormat {
        try validate()

        switch outputFormat {
        case .pcm:
            let pcmSpec = PCMSourceSpec(
                sampleRate: sampleRate,
                channels: channels,
                bitDepth: bitDepth,
                byteOrder: pcmByteOrder,
                isInterleaved: true
            )
            return try pcmSpec.makeAVAudioFormat()

        case .wav, .caf:
            guard let format = AVAudioFormat(
                commonFormat: bitDepth.commonFormat,
                sampleRate: sampleRate.rawValue,
                channels: channels.channelCount,
                interleaved: true
            ) else {
                throw ConversionError.invalidFormatConfiguration(
                    detail: "无法创建 \(outputFormat.displayName) 目标 PCM 格式。"
                )
            }
            return format

        case .m4a:
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate.rawValue,
                channels: channels.channelCount,
                interleaved: false
            ) else {
                throw ConversionError.invalidFormatConfiguration(
                    detail: "无法创建 M4A (AAC) 处理用 Float32 格式。"
                )
            }
            return format
        }
    }

    func makeOutputFileSettings() -> [String: Any] {
        switch outputFormat {
        case .wav, .caf:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate.rawValue,
                AVNumberOfChannelsKey: channels.rawValue,
                AVLinearPCMBitDepthKey: bitDepth.rawValue,
                AVLinearPCMIsFloatKey: bitDepth.isFloat,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        case .m4a:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate.rawValue,
                AVNumberOfChannelsKey: channels.rawValue,
                AVEncoderBitRateKey: effectiveAACBitRate
            ]
        case .pcm:
            return [:]
        }
    }
}

enum ConversionPreset: String, CaseIterable, Identifiable, Sendable {
    case voice16k
    case podcastM4A
    case lossless48k

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voice16k:
            return String(localized: "语音 16kHz")
        case .podcastM4A:
            return String(localized: "播客 M4A")
        case .lossless48k:
            return String(localized: "无损 48kHz")
        }
    }

    var subtitle: String {
        switch self {
        case .voice16k:
            return String(localized: "16 kHz · 单声道 · 16-bit WAV")
        case .podcastM4A:
            return String(localized: "44.1 kHz · 立体声 · 128 kbps M4A")
        case .lossless48k:
            return String(localized: "48 kHz · 立体声 · 32-bit Float WAV")
        }
    }

    var spec: AudioConversionSpec {
        switch self {
        case .voice16k:
            return AudioConversionSpec(
                outputFormat: .wav,
                sampleRate: .hz16000,
                channels: .mono,
                bitDepth: .int16
            )
        case .podcastM4A:
            return AudioConversionSpec(
                outputFormat: .m4a,
                sampleRate: .hz44100,
                channels: .stereo,
                aacBitRate: 128_000
            )
        case .lossless48k:
            return AudioConversionSpec(
                outputFormat: .wav,
                sampleRate: .hz48000,
                channels: .stereo,
                bitDepth: .float32
            )
        }
    }
}
