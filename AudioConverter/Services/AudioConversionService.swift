import AVFoundation
import CoreMedia
import Foundation

struct ConversionRequest: Sendable {
    let sourceURL: URL
    let mediaKind: SourceMediaKind
    let spec: AudioConversionSpec
    let pcmSourceSpec: PCMSourceSpec?
    let destinationDirectory: URL?
    let outputBaseName: String?

    init(
        sourceURL: URL,
        mediaKind: SourceMediaKind,
        spec: AudioConversionSpec,
        pcmSourceSpec: PCMSourceSpec? = nil,
        destinationDirectory: URL? = nil,
        outputBaseName: String? = nil
    ) {
        self.sourceURL = sourceURL
        self.mediaKind = mediaKind
        self.spec = spec
        self.pcmSourceSpec = pcmSourceSpec
        self.destinationDirectory = destinationDirectory
        self.outputBaseName = outputBaseName
    }
}

actor AudioConversionService {
    typealias ProgressHandler = @Sendable (ConversionProgress) -> Void

    init() {}

    func convert(
        _ request: ConversionRequest,
        onProgress: ProgressHandler? = nil
    ) async throws -> ConversionRecord {
        let didStartAccess = request.sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                request.sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        try Self.checkCancellation()
        try request.spec.validate()

        if request.mediaKind == .rawPCM && request.pcmSourceSpec == nil {
            throw ConversionError.missingPCMSourceSpec
        }

        let fileManager = FileManager.default
        let sourcePath = request.sourceURL.path
        let sourceFileName = request.sourceURL.lastPathComponent

        guard fileManager.fileExists(atPath: sourcePath) else {
            throw ConversionError.fileNotFound(fileName: sourceFileName)
        }
        guard fileManager.isReadableFile(atPath: sourcePath) else {
            throw ConversionError.fileAccessDenied(fileName: sourceFileName)
        }

        let sourceFileSize = try Self.fileSize(at: request.sourceURL, fileName: sourceFileName)
        guard sourceFileSize > 0 else {
            throw ConversionError.emptyAudioFile(fileName: sourceFileName)
        }

        let destinationDir = try Self.resolveAndEnsureDirectory(
            request.destinationDirectory ?? Self.defaultExportsDirectory()
        )
        let tempDir = try Self.resolveAndEnsureDirectory(
            fileManager.temporaryDirectory.appendingPathComponent(
                AppConstants.tempDirectoryName,
                isDirectory: true
            )
        )

        // 临时文件保留真实扩展名，确保 AVAudioFile 正确识别输出容器格式
        let tempURL = tempDir.appendingPathComponent(
            "\(UUID().uuidString).\(request.spec.outputFormat.fileExtension)"
        )

        var didPublishOutput = false
        defer {
            if !didPublishOutput {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        var throttler = ProgressThrottler(onProgress: onProgress)
        throttler.report(
            ConversionProgress(fractionCompleted: 0.0, processedFrames: 0, totalFrames: nil, stage: .preparing),
            force: true
        )

        try Self.checkCancellation()

        let reader: any PCMFrameReader
        switch request.mediaKind {
        case .audio:
            reader = try AVAudioFileFrameReader(url: request.sourceURL)
        case .rawPCM:
            guard let pcmSourceSpec = request.pcmSourceSpec else {
                throw ConversionError.missingPCMSourceSpec
            }
            reader = try RawPCMFrameReader(
                url: request.sourceURL,
                fileSize: sourceFileSize,
                spec: pcmSourceSpec
            )
        case .video:
            reader = try await AVAssetAudioFrameReader.make(
                url: request.sourceURL,
                targetChannels: request.spec.channels
            )
        }
        defer { reader.close() }

        try Self.checkCancellation()

        let estimatedRequiredBytes = Self.estimateRequiredBytes(
            durationSeconds: reader.estimatedDurationSeconds,
            spec: request.spec
        )
        try Self.ensureSufficientDiskSpace(
            requiredBytes: estimatedRequiredBytes,
            at: destinationDir
        )

        let converterTargetFormat = try Self.makeConverterTargetFormat(for: request.spec)
        let writer = try Self.makeWriter(
            tempURL: tempURL,
            spec: request.spec,
            converterTargetFormat: converterTargetFormat
        )

        let totalOutputFramesWritten = try Self.runStreamingPipeline(
            reader: reader,
            writer: writer,
            converterTargetFormat: converterTargetFormat,
            throttler: &throttler
        )

        guard totalOutputFramesWritten > 0 else {
            writer.abort()
            throw ConversionError.emptyAudioFile(fileName: sourceFileName)
        }

        try writer.finish()
        try Self.checkCancellation()

        throttler.report(
            ConversionProgress(
                fractionCompleted: 0.99,
                processedFrames: reader.totalFrames ?? totalOutputFramesWritten,
                totalFrames: reader.totalFrames,
                stage: .finalizing
            ),
            force: true
        )

        let baseName = Self.sanitizedBaseName(
            request.outputBaseName ?? request.sourceURL.deletingPathExtension().lastPathComponent
        )
        let finalURL = Self.makeUniqueOutputURL(
            in: destinationDir,
            baseName: baseName,
            fileExtension: request.spec.outputFormat.fileExtension
        )

        do {
            try fileManager.moveItem(at: tempURL, to: finalURL)
            didPublishOutput = true
        } catch {
            throw ConversionError.outputMoveFailed(detail: error.localizedDescription)
        }

        let outputFileSize = (try? Self.fileSize(at: finalURL, fileName: finalURL.lastPathComponent)) ?? 0
        let outputDuration = Double(totalOutputFramesWritten) / request.spec.sampleRate.rawValue

        throttler.report(
            ConversionProgress(
                fractionCompleted: 1.0,
                processedFrames: reader.totalFrames ?? totalOutputFramesWritten,
                totalFrames: reader.totalFrames,
                stage: .finalizing
            ),
            force: true
        )

        return ConversionRecord(
            sourceFileName: sourceFileName,
            outputURL: finalURL,
            outputFileName: finalURL.lastPathComponent,
            outputFileSizeBytes: outputFileSize,
            durationSeconds: outputDuration,
            spec: request.spec
        )
    }

    // MARK: - Pipeline

    private static func runStreamingPipeline(
        reader: any PCMFrameReader,
        writer: any PCMFrameWriter,
        converterTargetFormat: AVAudioFormat,
        throttler: inout ProgressThrottler
    ) throws -> Int64 {
        let capacity = AppConstants.streamBufferFrameCapacity
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: reader.format, frameCapacity: capacity) else {
            writer.abort()
            throw ConversionError.converterInitializationFailed(detail: "无法分配源音频缓冲（\(capacity) 帧）。")
        }

        var totalInputFramesRead: Int64 = 0
        var totalOutputFramesWritten: Int64 = 0
        let totalInputFrames = reader.totalFrames

        do {
            if formatsMatch(reader.format, converterTargetFormat) {
                while true {
                    try checkCancellation()
                    inputBuffer.frameLength = 0
                    let framesRead = try reader.read(into: inputBuffer, maxFrames: capacity)
                    if framesRead == 0 {
                        break
                    }
                    try writer.write(buffer: inputBuffer)
                    totalInputFramesRead += Int64(framesRead)
                    totalOutputFramesWritten += Int64(framesRead)

                    let fraction = Self.computeProgress(
                        processed: totalInputFramesRead,
                        total: totalInputFrames
                    )
                    throttler.report(
                        ConversionProgress(
                            fractionCompleted: fraction,
                            processedFrames: totalInputFramesRead,
                            totalFrames: totalInputFrames,
                            stage: .converting
                        )
                    )
                }
            } else {
                guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: converterTargetFormat, frameCapacity: capacity) else {
                    throw ConversionError.converterInitializationFailed(detail: "无法分配目标音频缓冲（\(capacity) 帧）。")
                }
                guard let converter = AVAudioConverter(from: reader.format, to: converterTargetFormat) else {
                    throw ConversionError.converterInitializationFailed(
                        detail: "无法在源格式与目标格式（\(converterTargetFormat.sampleRate) Hz, \(converterTargetFormat.channelCount) ch）之间创建转换器。"
                    )
                }
                converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue

                var reachedInputEOF = false
                var capturedInputError: Error?
                var emptyPostEOFCycles = 0

                convertLoop: while true {
                    try checkCancellation()

                    outputBuffer.frameLength = outputBuffer.frameCapacity
                    var convertError: NSError?

                    let status = converter.convert(to: outputBuffer, error: &convertError) { inNumPackets, outStatus in
                        if reachedInputEOF || Task.isCancelled {
                            outStatus.pointee = .endOfStream
                            inputBuffer.frameLength = 0
                            return nil
                        }

                        let maxToRead = min(inputBuffer.frameCapacity, max(1, inNumPackets))
                        do {
                            inputBuffer.frameLength = 0
                            let framesRead = try reader.read(into: inputBuffer, maxFrames: maxToRead)
                            if framesRead == 0 {
                                reachedInputEOF = true
                                outStatus.pointee = .endOfStream
                                inputBuffer.frameLength = 0
                                return nil
                            }
                            totalInputFramesRead += Int64(framesRead)
                            outStatus.pointee = .haveData
                            return inputBuffer
                        } catch {
                            capturedInputError = error
                            reachedInputEOF = true
                            outStatus.pointee = .endOfStream
                            inputBuffer.frameLength = 0
                            return nil
                        }
                    }

                    if let capturedInputError {
                        throw capturedInputError
                    }
                    try checkCancellation()

                    if let convertError {
                        throw ConversionError.conversionFailed(detail: convertError.localizedDescription)
                    }

                    if outputBuffer.frameLength > 0 {
                        try writer.write(buffer: outputBuffer)
                        totalOutputFramesWritten += Int64(outputBuffer.frameLength)
                        emptyPostEOFCycles = 0
                    }

                    let stage: ConversionProgress.Stage = reachedInputEOF ? .flushing : .converting
                    let fraction = reachedInputEOF
                        ? 0.96
                        : Self.computeProgress(processed: totalInputFramesRead, total: totalInputFrames)
                    throttler.report(
                        ConversionProgress(
                            fractionCompleted: fraction,
                            processedFrames: totalInputFramesRead,
                            totalFrames: totalInputFrames,
                            stage: stage
                        )
                    )

                    switch status {
                    case .haveData:
                        continue convertLoop
                    case .inputRanDry:
                        if reachedInputEOF && outputBuffer.frameLength == 0 {
                            emptyPostEOFCycles += 1
                            if emptyPostEOFCycles > 8 {
                                break convertLoop
                            }
                        }
                        continue convertLoop
                    case .endOfStream:
                        break convertLoop
                    case .error:
                        throw ConversionError.conversionFailed(detail: "AVAudioConverter 返回错误状态。")
                    @unknown default:
                        if reachedInputEOF && outputBuffer.frameLength == 0 {
                            break convertLoop
                        }
                        continue convertLoop
                    }
                }
            }
        } catch {
            writer.abort()
            if error is CancellationError {
                throw ConversionError.cancelled
            }
            throw error
        }

        return totalOutputFramesWritten
    }

    // MARK: - Helpers

    private static func checkCancellation() throws {
        if Task.isCancelled {
            throw ConversionError.cancelled
        }
    }

    private static func computeProgress(processed: Int64, total: Int64?) -> Double {
        guard let total, total > 0 else {
            return 0.0
        }
        return min(max(Double(processed) / Double(total) * 0.95, 0.0), 0.95)
    }

    private static func defaultExportsDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent(AppConstants.exportsDirectoryName, isDirectory: true)
    }

    private static func resolveAndEnsureDirectory(_ url: URL) throws -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                throw ConversionError.writeFailed(detail: "无法创建目录“\(url.lastPathComponent)”：\(error.localizedDescription)")
            }
        }
        return url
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

    private static func estimateRequiredBytes(durationSeconds: TimeInterval, spec: AudioConversionSpec) -> Int64 {
        let safeDuration = max(0, durationSeconds.isFinite ? durationSeconds : 0)
        let bytesPerSecond: Double
        switch spec.outputFormat {
        case .wav, .caf, .pcm:
            bytesPerSecond = spec.sampleRate.rawValue * Double(spec.channels.rawValue * spec.bitDepth.bytesPerSample)
        case .m4a:
            bytesPerSecond = Double(spec.effectiveAACBitRate) / 8.0
        }
        let estimatedAudioBytes = Int64((safeDuration * bytesPerSecond * 1.15).rounded(.up))
        return max(0, estimatedAudioBytes) + AppConstants.minimumFreeSpaceMarginBytes
    }

    private static func ensureSufficientDiskSpace(requiredBytes: Int64, at directory: URL) throws {
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        let available: Int64? = values?.volumeAvailableCapacityForImportantUsage
            ?? values?.volumeAvailableCapacity.map { Int64($0) }
        if let availableBytes = available, availableBytes < requiredBytes {
            throw ConversionError.insufficientDiskSpace(
                requiredBytes: requiredBytes,
                availableBytes: availableBytes
            )
        }
    }

    private static func makeConverterTargetFormat(for spec: AudioConversionSpec) throws -> AVAudioFormat {
        switch spec.outputFormat {
        case .pcm:
            // AVAudioPCMBuffer / AVAudioConverter 仅支持本机字节序，大端序由 RawPCMFrameWriter 写出时转换
            guard let format = AVAudioFormat(
                commonFormat: spec.bitDepth.commonFormat,
                sampleRate: spec.sampleRate.rawValue,
                channels: spec.channels.channelCount,
                interleaved: true
            ) else {
                throw ConversionError.invalidFormatConfiguration(detail: "无法创建裸 PCM 目标缓冲格式。")
            }
            return format
        case .wav, .caf, .m4a:
            return try spec.makeTargetPCMFormat()
        }
    }

    private static func makeWriter(
        tempURL: URL,
        spec: AudioConversionSpec,
        converterTargetFormat: AVAudioFormat
    ) throws -> any PCMFrameWriter {
        switch spec.outputFormat {
        case .pcm:
            return try RawPCMFrameWriter(url: tempURL, spec: spec)
        case .wav, .caf, .m4a:
            return try AVAudioFileFrameWriter(
                url: tempURL,
                settings: spec.makeOutputFileSettings(),
                processingFormat: converterTargetFormat
            )
        }
    }

    private static func formatsMatch(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        guard abs(lhs.sampleRate - rhs.sampleRate) < 0.001,
              lhs.channelCount == rhs.channelCount,
              lhs.commonFormat == rhs.commonFormat,
              lhs.isInterleaved == rhs.isInterleaved else {
            return false
        }
        let lDesc = lhs.streamDescription.pointee
        let rDesc = rhs.streamDescription.pointee
        return lDesc.mFormatID == rDesc.mFormatID
            && lDesc.mFormatFlags == rDesc.mFormatFlags
            && lDesc.mBytesPerFrame == rDesc.mBytesPerFrame
            && lDesc.mBitsPerChannel == rDesc.mBitsPerChannel
    }

    private static func sanitizedBaseName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = trimmed
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "converted" : cleaned
    }

    private static func makeUniqueOutputURL(
        in directory: URL,
        baseName: String,
        fileExtension: String
    ) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent("\(baseName).\(fileExtension)")
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        var index = 1
        while true {
            let next = directory.appendingPathComponent("\(baseName)_\(index).\(fileExtension)")
            if !fm.fileExists(atPath: next.path) {
                return next
            }
            index += 1
        }
    }
}

// MARK: - Progress Throttler

private struct ProgressThrottler {
    private let onProgress: AudioConversionService.ProgressHandler?
    private var lastReportTime: TimeInterval = 0
    private var lastFraction: Double = -1
    private var lastStage: ConversionProgress.Stage?

    init(onProgress: AudioConversionService.ProgressHandler?) {
        self.onProgress = onProgress
    }

    mutating func report(_ progress: ConversionProgress, force: Bool = false) {
        guard let onProgress else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let stageChanged = lastStage != progress.stage
        let elapsedEnough = (now - lastReportTime) >= AppConstants.progressThrottleInterval
        let deltaEnough = (progress.fractionCompleted - lastFraction) >= AppConstants.progressMinDelta

        if force || stageChanged || elapsedEnough || deltaEnough {
            lastReportTime = now
            lastFraction = progress.fractionCompleted
            lastStage = progress.stage
            onProgress(progress)
        }
    }
}

// MARK: - Byte Swap Helpers

private enum PCMByteSwapper {
    static func swapInPlace(pointer: UnsafeMutableRawPointer, byteCount: Int, bitDepth: AudioBitDepth) {
        switch bitDepth {
        case .int16:
            var offset = 0
            while offset + 2 <= byteCount {
                let value = pointer.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                pointer.storeBytes(of: value.byteSwapped, toByteOffset: offset, as: UInt16.self)
                offset += 2
            }
        case .float32:
            var offset = 0
            while offset + 4 <= byteCount {
                let value = pointer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                pointer.storeBytes(of: value.byteSwapped, toByteOffset: offset, as: UInt32.self)
                offset += 4
            }
        }
    }

    static func copySwapped(
        from source: UnsafeRawPointer,
        into destination: inout [UInt8],
        byteCount: Int,
        bitDepth: AudioBitDepth
    ) {
        if destination.count < byteCount {
            destination = [UInt8](repeating: 0, count: byteCount)
        }
        destination.withUnsafeMutableBytes { dstBytes in
            guard let dstPtr = dstBytes.baseAddress else { return }
            dstPtr.copyMemory(from: source, byteCount: byteCount)
            swapInPlace(pointer: dstPtr, byteCount: byteCount, bitDepth: bitDepth)
        }
    }
}

// MARK: - Frame Readers

private protocol PCMFrameReader: AnyObject {
    var format: AVAudioFormat { get }
    var totalFrames: Int64? { get }
    var estimatedDurationSeconds: TimeInterval { get }
    func read(into buffer: AVAudioPCMBuffer, maxFrames: AVAudioFrameCount) throws -> AVAudioFrameCount
    func close()
}

private final class AVAudioFileFrameReader: PCMFrameReader {
    let format: AVAudioFormat
    let totalFrames: Int64?
    let estimatedDurationSeconds: TimeInterval
    private var file: AVAudioFile?

    init(url: URL) throws {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw ConversionError.unsupportedFormat(detail: "无法打开音频文件“\(url.lastPathComponent)”：\(error.localizedDescription)")
        }
        guard audioFile.length > 0 else {
            throw ConversionError.emptyAudioFile(fileName: url.lastPathComponent)
        }
        self.file = audioFile
        self.format = audioFile.processingFormat
        self.totalFrames = audioFile.length
        self.estimatedDurationSeconds = audioFile.processingFormat.sampleRate > 0
            ? Double(audioFile.length) / audioFile.processingFormat.sampleRate
            : 0
    }

    func read(into buffer: AVAudioPCMBuffer, maxFrames: AVAudioFrameCount) throws -> AVAudioFrameCount {
        guard let file else { return 0 }
        let remaining = file.length - file.framePosition
        if remaining <= 0 {
            buffer.frameLength = 0
            return 0
        }
        let targetFrames = AVAudioFrameCount(min(Int64(min(maxFrames, buffer.frameCapacity)), remaining))
        guard targetFrames > 0 else {
            buffer.frameLength = 0
            return 0
        }
        do {
            try file.read(into: buffer, frameCount: targetFrames)
            return buffer.frameLength
        } catch {
            throw ConversionError.readFailed(detail: error.localizedDescription)
        }
    }

    func close() {
        if #available(iOS 18.0, *) {
            file?.close()
        }
        file = nil
    }
}

private final class RawPCMFrameReader: PCMFrameReader {
    let format: AVAudioFormat
    let totalFrames: Int64?
    let estimatedDurationSeconds: TimeInterval

    private let spec: PCMSourceSpec
    private let frameCount: Int64
    private var currentFrame: Int64 = 0
    private var fileHandle: FileHandle?

    init(url: URL, fileSize: Int64, spec: PCMSourceSpec) throws {
        let bytesPerFrame = spec.bytesPerFrame
        guard bytesPerFrame > 0, fileSize >= Int64(bytesPerFrame) else {
            throw ConversionError.emptyAudioFile(fileName: url.lastPathComponent)
        }
        // 使用本机字节序格式创建 AVAudioFormat，大端序字节交换在 read() 内完成
        guard let nativeFormat = AVAudioFormat(
            commonFormat: spec.bitDepth.commonFormat,
            sampleRate: spec.sampleRate.rawValue,
            channels: spec.channels.channelCount,
            interleaved: spec.isInterleaved
        ) else {
            throw ConversionError.invalidFormatConfiguration(detail: "无法为裸 PCM 创建本机字节序解码格式。")
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ConversionError.fileAccessDenied(fileName: url.lastPathComponent)
        }

        let frames = fileSize / Int64(bytesPerFrame)
        self.spec = spec
        self.format = nativeFormat
        self.frameCount = frames
        self.totalFrames = frames
        self.estimatedDurationSeconds = spec.sampleRate.rawValue > 0
            ? Double(frames) / spec.sampleRate.rawValue
            : 0
        self.fileHandle = handle
    }

    func read(into buffer: AVAudioPCMBuffer, maxFrames: AVAudioFrameCount) throws -> AVAudioFrameCount {
        guard let handle = fileHandle else { return 0 }
        let remaining = frameCount - currentFrame
        if remaining <= 0 {
            buffer.frameLength = 0
            return 0
        }

        let framesToRead = Int(min(Int64(min(maxFrames, buffer.frameCapacity)), remaining))
        guard framesToRead > 0 else {
            buffer.frameLength = 0
            return 0
        }

        let bytesPerSample = spec.bitDepth.bytesPerSample
        let channelCount = spec.channels.rawValue
        let shouldSwap = spec.byteOrder == .bigEndian
        let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)

        do {
            if spec.isInterleaved {
                let bytesToRead = framesToRead * bytesPerSample * channelCount
                guard let data = try handle.read(upToCount: bytesToRead), data.count >= bytesPerSample * channelCount else {
                    buffer.frameLength = 0
                    return 0
                }
                let actualFrames = data.count / (bytesPerSample * channelCount)
                let actualBytes = actualFrames * bytesPerSample * channelCount
                guard let dstPtr = abl[0].mData else {
                    throw ConversionError.readFailed(detail: "PCM 交错缓冲指针无效。")
                }
                data.withUnsafeBytes { rawBytes in
                    guard let srcPtr = rawBytes.baseAddress else { return }
                    dstPtr.copyMemory(from: srcPtr, byteCount: actualBytes)
                }
                if shouldSwap {
                    PCMByteSwapper.swapInPlace(pointer: dstPtr, byteCount: actualBytes, bitDepth: spec.bitDepth)
                }
                abl[0].mDataByteSize = UInt32(actualBytes)
                currentFrame += Int64(actualFrames)
                buffer.frameLength = AVAudioFrameCount(actualFrames)
                return AVAudioFrameCount(actualFrames)
            } else {
                let channelStrideBytes = UInt64(frameCount) * UInt64(bytesPerSample)
                let bytesPerChannelToRead = framesToRead * bytesPerSample
                var actualFrames = framesToRead

                for channel in 0..<channelCount {
                    let offset = UInt64(channel) * channelStrideBytes + UInt64(currentFrame) * UInt64(bytesPerSample)
                    try handle.seek(toOffset: offset)
                    guard let data = try handle.read(upToCount: bytesPerChannelToRead), data.count >= bytesPerSample else {
                        buffer.frameLength = 0
                        return 0
                    }
                    let readFramesForChannel = data.count / bytesPerSample
                    actualFrames = min(actualFrames, readFramesForChannel)
                    let copyBytes = actualFrames * bytesPerSample
                    guard channel < abl.count, let dstPtr = abl[channel].mData else {
                        throw ConversionError.readFailed(detail: "PCM 非交错缓冲指针无效。")
                    }
                    data.withUnsafeBytes { rawBytes in
                        guard let srcPtr = rawBytes.baseAddress else { return }
                        dstPtr.copyMemory(from: srcPtr, byteCount: copyBytes)
                    }
                    if shouldSwap {
                        PCMByteSwapper.swapInPlace(pointer: dstPtr, byteCount: copyBytes, bitDepth: spec.bitDepth)
                    }
                    abl[channel].mDataByteSize = UInt32(copyBytes)
                }
                currentFrame += Int64(actualFrames)
                buffer.frameLength = AVAudioFrameCount(actualFrames)
                return AVAudioFrameCount(actualFrames)
            }
        } catch let error as ConversionError {
            throw error
        } catch {
            throw ConversionError.readFailed(detail: error.localizedDescription)
        }
    }

    func close() {
        try? fileHandle?.close()
        fileHandle = nil
    }
}

private final class AVAssetAudioFrameReader: PCMFrameReader {
    let format: AVAudioFormat
    let totalFrames: Int64?
    let estimatedDurationSeconds: TimeInterval

    private let assetReader: AVAssetReader
    private let trackOutput: AVAssetReaderTrackOutput
    private let bytesPerFrame: Int

    private var currentSampleBuffer: CMSampleBuffer?
    private var currentBlockBuffer: CMBlockBuffer?
    private var currentByteOffset: Int = 0
    private var currentTotalBytes: Int = 0
    private var reachedEOF: Bool = false

    private init(
        assetReader: AVAssetReader,
        trackOutput: AVAssetReaderTrackOutput,
        format: AVAudioFormat,
        totalFrames: Int64?,
        estimatedDurationSeconds: TimeInterval
    ) {
        self.assetReader = assetReader
        self.trackOutput = trackOutput
        self.format = format
        self.totalFrames = totalFrames
        self.estimatedDurationSeconds = estimatedDurationSeconds
        self.bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
    }

    static func make(url: URL, targetChannels: AudioChannelLayout) async throws -> AVAssetAudioFrameReader {
        let fileName = url.lastPathComponent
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
        let duration = (assetDuration.isNumeric && assetDuration.seconds > 0) ? assetDuration : trackDuration
        guard duration.isNumeric, duration.seconds > 0 else {
            throw ConversionError.emptyAudioFile(fileName: fileName)
        }

        var nativeSampleRate: Double = 44_100
        var nativeChannels: Int = targetChannels.rawValue
        if let descriptions = try? await track.load(.formatDescriptions) {
            for item in descriptions {
                let desc = item
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    if asbd.mSampleRate.isFinite, asbd.mSampleRate > 0 {
                        nativeSampleRate = asbd.mSampleRate
                    }
                    if asbd.mChannelsPerFrame > 0 {
                        nativeChannels = Int(asbd.mChannelsPerFrame)
                    }
                    break
                }
            }
        }

        // 若源是多声道环绕声，则由 AVAssetReaderTrackOutput 安全混音至目标单/立体声
        let readerChannels = (1...2).contains(nativeChannels) ? nativeChannels : targetChannels.rawValue

        guard let readerFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: nativeSampleRate,
            channels: AVAudioChannelCount(readerChannels),
            interleaved: true
        ) else {
            throw ConversionError.invalidFormatConfiguration(detail: "无法为视频音轨创建解码格式。")
        }

        let assetReader: AVAssetReader
        do {
            assetReader = try AVAssetReader(asset: asset)
        } catch {
            throw ConversionError.readFailed(detail: "无法初始化 AVAssetReader：\(error.localizedDescription)")
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: nativeSampleRate,
            AVNumberOfChannelsKey: readerChannels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false

        guard assetReader.canAdd(trackOutput) else {
            throw ConversionError.unsupportedFormat(detail: "无法添加视频音轨解码输出。")
        }
        assetReader.add(trackOutput)

        guard assetReader.startReading() else {
            let detail = assetReader.error?.localizedDescription ?? "未知错误"
            throw ConversionError.readFailed(detail: "启动视频音轨读取失败：\(detail)")
        }

        let estimatedFrames = Int64((duration.seconds * nativeSampleRate).rounded())
        return AVAssetAudioFrameReader(
            assetReader: assetReader,
            trackOutput: trackOutput,
            format: readerFormat,
            totalFrames: estimatedFrames > 0 ? estimatedFrames : nil,
            estimatedDurationSeconds: duration.seconds
        )
    }

    func read(into buffer: AVAudioPCMBuffer, maxFrames: AVAudioFrameCount) throws -> AVAudioFrameCount {
        guard bytesPerFrame > 0 else { return 0 }
        let frameLimit = Int(min(maxFrames, buffer.frameCapacity))
        guard frameLimit > 0 else {
            buffer.frameLength = 0
            return 0
        }

        let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard let dstBasePtr = abl[0].mData else {
            throw ConversionError.readFailed(detail: "视频音轨输出缓冲指针无效。")
        }

        var framesCopied = 0
        while framesCopied < frameLimit {
            if currentBlockBuffer == nil || currentByteOffset >= currentTotalBytes {
                currentSampleBuffer = nil
                currentBlockBuffer = nil
                currentByteOffset = 0
                currentTotalBytes = 0

                if reachedEOF {
                    break
                }
                guard let nextSampleBuffer = trackOutput.copyNextSampleBuffer() else {
                    reachedEOF = true
                    if assetReader.status == .failed {
                        let detail = assetReader.error?.localizedDescription ?? "未知错误"
                        throw ConversionError.readFailed(detail: "读取视频音轨失败：\(detail)")
                    }
                    break
                }
                guard let blockBuffer = CMSampleBufferGetDataBuffer(nextSampleBuffer) else {
                    continue
                }
                let dataLength = CMBlockBufferGetDataLength(blockBuffer)
                if dataLength < bytesPerFrame {
                    continue
                }
                currentSampleBuffer = nextSampleBuffer
                currentBlockBuffer = blockBuffer
                currentByteOffset = 0
                currentTotalBytes = dataLength
            }

            guard let blockBuffer = currentBlockBuffer else { continue }
            let remainingBytes = currentTotalBytes - currentByteOffset
            if remainingBytes < bytesPerFrame {
                currentByteOffset = currentTotalBytes
                continue
            }

            let framesNeeded = frameLimit - framesCopied
            let bytesToCopy = min(framesNeeded * bytesPerFrame, (remainingBytes / bytesPerFrame) * bytesPerFrame)
            let dstPtr = dstBasePtr.advanced(by: framesCopied * bytesPerFrame)
            let copyStatus = CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: currentByteOffset,
                dataLength: bytesToCopy,
                destination: dstPtr
            )
            guard copyStatus == kCMBlockBufferNoErr else {
                throw ConversionError.readFailed(detail: "拷贝视频音轨采样数据失败（状态码 \(copyStatus)）。")
            }

            currentByteOffset += bytesToCopy
            framesCopied += bytesToCopy / bytesPerFrame
        }

        abl[0].mDataByteSize = UInt32(framesCopied * bytesPerFrame)
        buffer.frameLength = AVAudioFrameCount(framesCopied)
        return AVAudioFrameCount(framesCopied)
    }

    func close() {
        currentSampleBuffer = nil
        currentBlockBuffer = nil
        currentByteOffset = 0
        currentTotalBytes = 0
        if assetReader.status == .reading {
            assetReader.cancelReading()
        }
    }
}

// MARK: - Frame Writers

private protocol PCMFrameWriter: AnyObject {
    func write(buffer: AVAudioPCMBuffer) throws
    func finish() throws
    func abort()
}

private final class AVAudioFileFrameWriter: PCMFrameWriter {
    private var file: AVAudioFile?

    init(
        url: URL,
        settings: [String: Any],
        processingFormat: AVAudioFormat
    ) throws {
        do {
            self.file = try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: processingFormat.commonFormat,
                interleaved: processingFormat.isInterleaved
            )
        } catch {
            throw ConversionError.converterInitializationFailed(
                detail: "无法创建输出文件“\(url.lastPathComponent)”：\(error.localizedDescription)"
            )
        }
    }

    func write(buffer: AVAudioPCMBuffer) throws {
        guard let file else {
            throw ConversionError.writeFailed(detail: "输出文件句柄已关闭。")
        }
        guard buffer.frameLength > 0 else { return }
        do {
            try file.write(from: buffer)
        } catch {
            throw ConversionError.writeFailed(detail: error.localizedDescription)
        }
    }

    func finish() throws {
        if #available(iOS 18.0, *) {
            file?.close()
        }
        file = nil
    }

    func abort() {
        if #available(iOS 18.0, *) {
            file?.close()
        }
        file = nil
    }
}

private final class RawPCMFrameWriter: PCMFrameWriter {
    private var fileHandle: FileHandle?
    private let bitDepth: AudioBitDepth
    private let shouldSwapToBigEndian: Bool
    private var swapScratch: [UInt8]

    init(url: URL, spec: AudioConversionSpec) throws {
        let fm = FileManager.default
        guard fm.createFile(atPath: url.path, contents: nil, attributes: nil) else {
            throw ConversionError.writeFailed(detail: "无法创建裸 PCM 临时文件。")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw ConversionError.writeFailed(detail: "无法打开裸 PCM 临时文件：\(error.localizedDescription)")
        }

        self.fileHandle = handle
        self.bitDepth = spec.bitDepth
        self.shouldSwapToBigEndian = (spec.pcmByteOrder == .bigEndian)
        if shouldSwapToBigEndian {
            let bytesPerFrame = spec.bitDepth.bytesPerSample * spec.channels.rawValue
            self.swapScratch = [UInt8](
                repeating: 0,
                count: Int(AppConstants.streamBufferFrameCapacity) * bytesPerFrame
            )
        } else {
            self.swapScratch = []
        }
    }

    func write(buffer: AVAudioPCMBuffer) throws {
        guard let handle = fileHandle else {
            throw ConversionError.writeFailed(detail: "裸 PCM 输出文件句柄已关闭。")
        }
        guard buffer.frameLength > 0 else { return }

        let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard let srcPtr = abl[0].mData else {
            throw ConversionError.writeFailed(detail: "裸 PCM 输出缓冲指针无效。")
        }
        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        let byteCount = Int(buffer.frameLength) * bytesPerFrame
        guard byteCount > 0 else { return }

        do {
            if shouldSwapToBigEndian {
                PCMByteSwapper.copySwapped(
                    from: srcPtr,
                    into: &swapScratch,
                    byteCount: byteCount,
                    bitDepth: bitDepth
                )
                try swapScratch.withUnsafeBytes { rawBytes in
                    guard let base = rawBytes.baseAddress else { return }
                    let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: byteCount, deallocator: .none)
                    try handle.write(contentsOf: data)
                }
            } else {
                let data = Data(bytesNoCopy: srcPtr, count: byteCount, deallocator: .none)
                try handle.write(contentsOf: data)
            }
        } catch {
            throw ConversionError.writeFailed(detail: error.localizedDescription)
        }
    }

    func finish() throws {
        guard let handle = fileHandle else { return }
        do {
            try handle.close()
            fileHandle = nil
        } catch {
            fileHandle = nil
            throw ConversionError.writeFailed(detail: "关闭裸 PCM 文件失败：\(error.localizedDescription)")
        }
    }

    func abort() {
        try? fileHandle?.close()
        fileHandle = nil
    }
}
