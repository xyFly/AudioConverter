import AVFoundation
import CoreMedia
import Foundation
import UniformTypeIdentifiers

actor AudioMetadataService {
    init() {}

    nonisolated static func detectMediaKind(for url: URL) -> SourceMediaKind {
        let ext = url.pathExtension.lowercased()
        if ext == "pcm" || ext == "raw" {
            return .rawPCM
        }
        if ["mov", "mp4", "m4v", "qt"].contains(ext) {
            return .video
        }
        if let utType = UTType(filenameExtension: ext), utType.conforms(to: .movie) {
            return .video
        }
        return .audio
    }

    func extractMetadata(
        from url: URL,
        pcmSourceSpec: PCMSourceSpec? = nil
    ) async throws -> AudioMetadata {
        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let fm = FileManager.default
        let fileName = url.lastPathComponent
        guard fm.fileExists(atPath: url.path) else {
            throw ConversionError.fileNotFound(fileName: fileName)
        }
        guard fm.isReadableFile(atPath: url.path) else {
            throw ConversionError.fileAccessDenied(fileName: fileName)
        }

        let fileSize = try Self.fileSize(at: url, fileName: fileName)
        guard fileSize > 0 else {
            throw ConversionError.emptyAudioFile(fileName: fileName)
        }

        let mediaKind = Self.detectMediaKind(for: url)
        switch mediaKind {
        case .rawPCM:
            let spec = pcmSourceSpec ?? PCMSourceSpec()
            let bytesPerFrame = spec.bytesPerFrame
            let totalFrames = bytesPerFrame > 0 ? fileSize / Int64(bytesPerFrame) : 0
            guard totalFrames > 0 else {
                throw ConversionError.emptyAudioFile(fileName: fileName)
            }
            let duration = Double(totalFrames) / spec.sampleRate.rawValue
            let bitRate = spec.sampleRate.rawValue * Double(bytesPerFrame * 8)
            return AudioMetadata(
                fileURL: url,
                fileName: fileName,
                fileSizeBytes: fileSize,
                durationSeconds: duration,
                sourceFormatDescription: "Raw PCM",
                mediaKind: .rawPCM,
                sampleRate: spec.sampleRate.rawValue,
                channelCount: spec.channels.rawValue,
                bitDepth: spec.bitDepth.rawValue,
                bitRate: bitRate,
                totalFrames: totalFrames
            )

        case .audio:
            var audioFile: AVAudioFile?
            do {
                audioFile = try AVAudioFile(forReading: url)
            } catch {
                throw ConversionError.unsupportedFormat(detail: "无法解析音频文件“\(fileName)”：\(error.localizedDescription)")
            }
            defer {
                if #available(iOS 18.0, *) {
                    audioFile?.close()
                }
                audioFile = nil
            }

            guard let file = audioFile, file.length > 0 else {
                throw ConversionError.emptyAudioFile(fileName: fileName)
            }

            let sampleRate = file.fileFormat.sampleRate
            let channelCount = Int(file.fileFormat.channelCount)
            let bitDepth = file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int
            let duration = sampleRate > 0 ? Double(file.length) / sampleRate : 0

            var bitRate: Double?
            let asset = AVURLAsset(url: url)
            if let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first,
               let estimatedRate = try? await audioTrack.load(.estimatedDataRate),
               estimatedRate.isFinite, estimatedRate > 0 {
                bitRate = Double(estimatedRate)
            } else if duration > 0 {
                bitRate = Double(fileSize * 8) / duration
            }

            return AudioMetadata(
                fileURL: url,
                fileName: fileName,
                fileSizeBytes: fileSize,
                durationSeconds: duration,
                sourceFormatDescription: Self.friendlyAudioFormatName(for: url),
                mediaKind: .audio,
                sampleRate: sampleRate,
                channelCount: channelCount,
                bitDepth: bitDepth,
                bitRate: bitRate,
                totalFrames: file.length
            )

        case .video:
            let asset = AVURLAsset(url: url)
            let audioTracks: [AVAssetTrack]
            do {
                audioTracks = try await asset.loadTracks(withMediaType: .audio)
            } catch {
                throw ConversionError.readFailed(detail: "无法加载视频音轨“\(fileName)”：\(error.localizedDescription)")
            }
            guard let track = audioTracks.first else {
                throw ConversionError.noAudioTrackFound(fileName: fileName)
            }

            let assetDuration = (try? await asset.load(.duration)) ?? .invalid
            let trackDuration = (try? await track.load(.timeRange).duration) ?? .invalid
            let resolvedDuration = (assetDuration.isNumeric && assetDuration.seconds > 0) ? assetDuration : trackDuration
            guard resolvedDuration.isNumeric, resolvedDuration.seconds > 0 else {
                throw ConversionError.emptyAudioFile(fileName: fileName)
            }

            var sampleRate: Double = 44_100
            var channelCount: Int = 2
            var bitDepth: Int?

            if let descriptions = try? await track.load(.formatDescriptions) {
                for desc in descriptions {
                    if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                        if asbd.mSampleRate.isFinite, asbd.mSampleRate > 0 {
                            sampleRate = asbd.mSampleRate
                        }
                        if asbd.mChannelsPerFrame > 0 {
                            channelCount = Int(asbd.mChannelsPerFrame)
                        }
                        if asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBitsPerChannel > 0 {
                            bitDepth = Int(asbd.mBitsPerChannel)
                        }
                        break
                    }
                }
            }

            var bitRate: Double?
            if let estimatedRate = try? await track.load(.estimatedDataRate),
               estimatedRate.isFinite, estimatedRate > 0 {
                bitRate = Double(estimatedRate)
            }

            let ext = url.pathExtension.uppercased()
            let formatDescription = ext.isEmpty ? "视频音轨" : "\(ext) (视频音轨)"
            let estimatedFrames = Int64((resolvedDuration.seconds * sampleRate).rounded())

            return AudioMetadata(
                fileURL: url,
                fileName: fileName,
                fileSizeBytes: fileSize,
                durationSeconds: resolvedDuration.seconds,
                sourceFormatDescription: formatDescription,
                mediaKind: .video,
                sampleRate: sampleRate,
                channelCount: channelCount,
                bitDepth: bitDepth,
                bitRate: bitRate,
                totalFrames: estimatedFrames > 0 ? estimatedFrames : nil
            )
        }
    }

    func sampleWaveform(
        from url: URL,
        mediaKind: SourceMediaKind,
        pcmSourceSpec: PCMSourceSpec? = nil,
        bucketCount: Int = 48
    ) async -> [Float] {
        let clampedBuckets = min(max(bucketCount, 8), 128)
        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard !Task.isCancelled else { return [] }

        switch mediaKind {
        case .audio:
            return Self.sampleAudioFileWaveform(url: url, bucketCount: clampedBuckets)
        case .rawPCM:
            return Self.sampleRawPCMWaveform(
                url: url,
                spec: pcmSourceSpec ?? PCMSourceSpec(),
                bucketCount: clampedBuckets
            )
        case .video:
            return await Self.sampleVideoWaveform(url: url, bucketCount: clampedBuckets)
        }
    }

    // MARK: - Waveform Sampling (Fixed 4096-Frame Streaming)

    private static func sampleAudioFileWaveform(url: URL, bucketCount: Int) -> [Float] {
        var audioFile: AVAudioFile?
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            return []
        }
        defer {
            if #available(iOS 18.0, *) {
                audioFile?.close()
            }
            audioFile = nil
        }

        guard let file = audioFile, file.length > 0 else { return [] }
        let totalFrames = file.length
        let capacity = AppConstants.streamBufferFrameCapacity
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else {
            return []
        }

        var buckets = [Float](repeating: 0, count: bucketCount)
        var processedFrames: Int64 = 0
        let channelCount = Int(file.processingFormat.channelCount)

        while file.framePosition < totalFrames {
            if Task.isCancelled { return [] }
            let remaining = totalFrames - file.framePosition
            let framesToRead = AVAudioFrameCount(min(Int64(capacity), remaining))
            guard framesToRead > 0 else { break }

            do {
                buffer.frameLength = 0
                try file.read(into: buffer, frameCount: framesToRead)
            } catch {
                break
            }

            let count = Int(buffer.frameLength)
            if count == 0 { break }

            if let channelData = buffer.floatChannelData {
                for i in 0..<count {
                    let frameIndex = processedFrames + Int64(i)
                    let bucket = min(bucketCount - 1, Int((frameIndex * Int64(bucketCount)) / totalFrames))
                    var framePeak: Float = 0
                    for ch in 0..<channelCount {
                        let sample = abs(channelData[ch][i])
                        if sample > framePeak { framePeak = sample }
                    }
                    if framePeak > buckets[bucket] {
                        buckets[bucket] = framePeak
                    }
                }
            }
            processedFrames += Int64(count)
        }

        return normalize(buckets)
    }

    private static func sampleRawPCMWaveform(
        url: URL,
        spec: PCMSourceSpec,
        bucketCount: Int
    ) -> [Float] {
        guard let fileSize = try? fileSize(at: url, fileName: url.lastPathComponent),
              spec.bytesPerFrame > 0 else {
            return []
        }
        let totalFrames = fileSize / Int64(spec.bytesPerFrame)
        guard totalFrames > 0 else { return [] }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        let bytesPerSample = spec.bitDepth.bytesPerSample
        let channelCount = spec.channels.rawValue
        let chunkFrames = Int(AppConstants.streamBufferFrameCapacity)
        let isBigEndian = spec.byteOrder == .bigEndian
        let isFloat = spec.bitDepth.isFloat

        var buckets = [Float](repeating: 0, count: bucketCount)
        var processedFrames: Int64 = 0

        if spec.isInterleaved {
            let bytesPerFrame = spec.bytesPerFrame
            while processedFrames < totalFrames {
                if Task.isCancelled { return [] }
                let framesToRead = Int(min(Int64(chunkFrames), totalFrames - processedFrames))
                let bytesToRead = framesToRead * bytesPerFrame
                guard let data = try? handle.read(upToCount: bytesToRead),
                      data.count >= bytesPerFrame else {
                    break
                }
                let actualFrames = data.count / bytesPerFrame
                data.withUnsafeBytes { rawBytes in
                    guard let base = rawBytes.baseAddress else { return }
                    for frame in 0..<actualFrames {
                        let bucket = min(bucketCount - 1, Int(((processedFrames + Int64(frame)) * Int64(bucketCount)) / totalFrames))
                        var framePeak: Float = 0
                        for ch in 0..<channelCount {
                            let offset = (frame * channelCount + ch) * bytesPerSample
                            let amp = readNormalizedMagnitude(
                                from: base,
                                byteOffset: offset,
                                isFloat: isFloat,
                                isBigEndian: isBigEndian
                            )
                            if amp > framePeak { framePeak = amp }
                        }
                        if framePeak > buckets[bucket] {
                            buckets[bucket] = framePeak
                        }
                    }
                }
                processedFrames += Int64(actualFrames)
            }
        } else {
            let channelStride = UInt64(totalFrames) * UInt64(bytesPerSample)
            while processedFrames < totalFrames {
                if Task.isCancelled { return [] }
                let framesToRead = Int(min(Int64(chunkFrames), totalFrames - processedFrames))
                let bytesToRead = framesToRead * bytesPerSample
                for ch in 0..<channelCount {
                    let offset = UInt64(ch) * channelStride + UInt64(processedFrames) * UInt64(bytesPerSample)
                    do {
                        try handle.seek(toOffset: offset)
                        guard let data = try handle.read(upToCount: bytesToRead),
                              data.count >= bytesPerSample else {
                            continue
                        }
                        let actualFrames = data.count / bytesPerSample
                        data.withUnsafeBytes { rawBytes in
                            guard let base = rawBytes.baseAddress else { return }
                            for frame in 0..<actualFrames {
                                let bucket = min(bucketCount - 1, Int(((processedFrames + Int64(frame)) * Int64(bucketCount)) / totalFrames))
                                let amp = readNormalizedMagnitude(
                                    from: base,
                                    byteOffset: frame * bytesPerSample,
                                    isFloat: isFloat,
                                    isBigEndian: isBigEndian
                                )
                                if amp > buckets[bucket] {
                                    buckets[bucket] = amp
                                }
                            }
                        }
                    } catch {
                        return []
                    }
                }
                processedFrames += Int64(framesToRead)
            }
        }

        return normalize(buckets)
    }

    private static func sampleVideoWaveform(url: URL, bucketCount: Int) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            return []
        }

        let assetDuration = (try? await asset.load(.duration)) ?? .invalid
        let trackDuration = (try? await track.load(.timeRange).duration) ?? .invalid
        let resolvedDuration = (assetDuration.isNumeric && assetDuration.seconds > 0) ? assetDuration : trackDuration
        guard resolvedDuration.isNumeric, resolvedDuration.seconds > 0 else {
            return []
        }

        let sampleRate: Double = 8_000
        let channels = 1
        let estimatedTotalFrames = max(1, Int64((resolvedDuration.seconds * sampleRate).rounded()))

        guard let reader = try? AVAssetReader(asset: asset) else {
            return []
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        let bytesPerSample = MemoryLayout<Float>.size
        let chunkFrames = Int(AppConstants.streamBufferFrameCapacity)
        var scratch = [UInt8](repeating: 0, count: chunkFrames * bytesPerSample)
        var buckets = [Float](repeating: 0, count: bucketCount)
        var processedFrames: Int64 = 0

        while let sampleBuffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { return [] }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let totalBytes = CMBlockBufferGetDataLength(blockBuffer)
            var offset = 0

            while offset + bytesPerSample <= totalBytes {
                if Task.isCancelled { return [] }
                let bytesToCopy = min(scratch.count, ((totalBytes - offset) / bytesPerSample) * bytesPerSample)
                guard bytesToCopy >= bytesPerSample else { break }

                let copyStatus = scratch.withUnsafeMutableBytes { dstBytes -> OSStatus in
                    guard let dst = dstBytes.baseAddress else { return -1 }
                    return CMBlockBufferCopyDataBytes(
                        blockBuffer,
                        atOffset: offset,
                        dataLength: bytesToCopy,
                        destination: dst
                    )
                }
                guard copyStatus == kCMBlockBufferNoErr else { break }

                let frames = bytesToCopy / bytesPerSample
                scratch.withUnsafeBytes { rawBytes in
                    guard let base = rawBytes.baseAddress else { return }
                    for i in 0..<frames {
                        let sample = abs(base.loadUnaligned(fromByteOffset: i * bytesPerSample, as: Float.self))
                        let frameIndex = processedFrames + Int64(i)
                        let bucket = min(bucketCount - 1, Int((frameIndex * Int64(bucketCount)) / estimatedTotalFrames))
                        if sample.isFinite && sample > buckets[bucket] {
                            buckets[bucket] = sample
                        }
                    }
                }
                processedFrames += Int64(frames)
                offset += bytesToCopy
            }
        }

        return normalize(buckets)
    }

    // MARK: - Helpers

    private static func readNormalizedMagnitude(
        from base: UnsafeRawPointer,
        byteOffset: Int,
        isFloat: Bool,
        isBigEndian: Bool
    ) -> Float {
        if isFloat {
            let rawBits = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self)
            let bits = isBigEndian ? rawBits.byteSwapped : rawBits
            let value = Float(bitPattern: bits)
            return value.isFinite ? abs(value) : 0
        } else {
            let rawBits = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt16.self)
            let bits = isBigEndian ? rawBits.byteSwapped : rawBits
            let signed = Int16(bitPattern: bits)
            let magnitude = abs(Float(signed)) / Float(Int16.max)
            return min(magnitude, 1.0)
        }
    }

    private static func normalize(_ buckets: [Float]) -> [Float] {
        guard let maxPeak = buckets.max(), maxPeak > 0 else {
            return buckets
        }
        return buckets.map { min(max($0 / maxPeak, 0), 1) }
    }

    private static func fileSize(at url: URL, fileName: String) throws -> Int64 {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize {
                return Int64(size)
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attrs[.size] as? NSNumber {
                return size.int64Value
            }
            return 0
        } catch {
            throw ConversionError.readFailed(detail: "无法获取“\(fileName)”的文件大小：\(error.localizedDescription)")
        }
    }

    private static func friendlyAudioFormatName(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "wav", "wave": return "WAV"
        case "m4a": return "M4A (AAC)"
        case "mp3": return "MP3"
        case "caf": return "CAF"
        case "flac": return "FLAC"
        case "aac": return "AAC"
        case "aif", "aiff": return "AIFF"
        case "": return "音频"
        default: return url.pathExtension.uppercased()
        }
    }
}
