import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
@testable import AudioConverter

final class AudioConversionServiceTests: XCTestCase {
    private var sandboxDir: URL!
    private var outputDir: URL!
    private let service = AudioConversionService()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioConversionServiceTests-\(UUID().uuidString)", isDirectory: true)
        sandboxDir = base
        outputDir = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let sandboxDir {
            try? FileManager.default.removeItem(at: sandboxDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Format Conversions

    func testWavToWavResampleDownmixAndInt16() async throws {
        let sourceURL = sandboxDir.appendingPathComponent("sine_44k_stereo.wav")
        try makeSineWaveFile(
            at: sourceURL,
            sampleRate: 44_100,
            channels: 2,
            durationSeconds: 1.0,
            frequency: 440,
            amplitude: 0.5
        )

        let spec = AudioConversionSpec(
            outputFormat: .wav,
            sampleRate: .hz16000,
            channels: .mono,
            bitDepth: .int16
        )
        let request = ConversionRequest(
            sourceURL: sourceURL,
            mediaKind: .audio,
            spec: spec,
            destinationDirectory: outputDir
        )

        let recorder = ProgressRecorder()
        let record = try await service.convert(request) { progress in
            recorder.append(progress)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: record.outputURL.path))
        XCTAssertEqual(record.outputURL.pathExtension, "wav")
        XCTAssertGreaterThan(record.outputFileSizeBytes, 0)
        XCTAssertEqual(record.durationSeconds, 1.0, accuracy: 0.05)

        let outputFile = try AVAudioFile(forReading: record.outputURL)
        XCTAssertEqual(outputFile.fileFormat.sampleRate, 16_000, accuracy: 1.0)
        XCTAssertEqual(outputFile.fileFormat.channelCount, 1)
        XCTAssertEqual(outputFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, 16)
        let outDuration = Double(outputFile.length) / outputFile.fileFormat.sampleRate
        XCTAssertEqual(outDuration, 1.0, accuracy: 0.05)

        let events = recorder.snapshot()
        XCTAssertEqual(events.first?.stage, .preparing)
        XCTAssertEqual(events.last?.fractionCompleted, 1.0)
    }

    func testWavToM4A() async throws {
        let sourceURL = sandboxDir.appendingPathComponent("tone.wav")
        try makeSineWaveFile(
            at: sourceURL,
            sampleRate: 44_100,
            channels: 2,
            durationSeconds: 0.6,
            frequency: 523.25,
            amplitude: 0.4
        )

        let spec = AudioConversionSpec(
            outputFormat: .m4a,
            sampleRate: .hz48000,
            channels: .stereo,
            aacBitRate: 128_000
        )
        let record = try await service.convert(
            ConversionRequest(
                sourceURL: sourceURL,
                mediaKind: .audio,
                spec: spec,
                destinationDirectory: outputDir
            )
        )

        XCTAssertEqual(record.outputURL.pathExtension, "m4a")
        XCTAssertGreaterThan(record.outputFileSizeBytes, 0)
        let outputFile = try AVAudioFile(forReading: record.outputURL)
        XCTAssertGreaterThan(outputFile.length, 0)
        XCTAssertEqual(outputFile.fileFormat.sampleRate, 48_000, accuracy: 1.0)
    }

    func testWavToCAF() async throws {
        let sourceURL = sandboxDir.appendingPathComponent("tone_caf.wav")
        try makeSineWaveFile(
            at: sourceURL,
            sampleRate: 48_000,
            channels: 1,
            durationSeconds: 0.5,
            frequency: 880,
            amplitude: 0.3
        )

        let spec = AudioConversionSpec(
            outputFormat: .caf,
            sampleRate: .hz48000,
            channels: .mono,
            bitDepth: .float32
        )
        let record = try await service.convert(
            ConversionRequest(
                sourceURL: sourceURL,
                mediaKind: .audio,
                spec: spec,
                destinationDirectory: outputDir
            )
        )

        XCTAssertEqual(record.outputURL.pathExtension, "caf")
        let outputFile = try AVAudioFile(forReading: record.outputURL)
        XCTAssertEqual(outputFile.fileFormat.sampleRate, 48_000, accuracy: 1.0)
        XCTAssertEqual(outputFile.fileFormat.channelCount, 1)
        XCTAssertEqual(outputFile.length, 24_000)
    }

    func testWavToRawPCMLittleAndBigEndianRoundTrip() async throws {
        let sourceURL = sandboxDir.appendingPathComponent("roundtrip.wav")
        let expectedFrames: Int64 = 16_000
        try makeSineWaveFile(
            at: sourceURL,
            sampleRate: 16_000,
            channels: 2,
            durationSeconds: 1.0,
            frequency: 440,
            amplitude: 0.5
        )

        // Little-endian raw PCM export
        let leSpec = AudioConversionSpec(
            outputFormat: .pcm,
            sampleRate: .hz16000,
            channels: .stereo,
            bitDepth: .int16,
            pcmByteOrder: .littleEndian
        )
        let leRecord = try await service.convert(
            ConversionRequest(
                sourceURL: sourceURL,
                mediaKind: .audio,
                spec: leSpec,
                destinationDirectory: outputDir,
                outputBaseName: "roundtrip_le"
            )
        )
        XCTAssertEqual(leRecord.outputFileSizeBytes, expectedFrames * 4)

        // Big-endian raw PCM export
        let beSpec = AudioConversionSpec(
            outputFormat: .pcm,
            sampleRate: .hz16000,
            channels: .stereo,
            bitDepth: .int16,
            pcmByteOrder: .bigEndian
        )
        let beRecord = try await service.convert(
            ConversionRequest(
                sourceURL: sourceURL,
                mediaKind: .audio,
                spec: beSpec,
                destinationDirectory: outputDir,
                outputBaseName: "roundtrip_be"
            )
        )
        XCTAssertEqual(beRecord.outputFileSizeBytes, expectedFrames * 4)

        // Big-endian raw PCM back to WAV
        let pcmSourceSpec = PCMSourceSpec(
            sampleRate: .hz16000,
            channels: .stereo,
            bitDepth: .int16,
            byteOrder: .bigEndian,
            isInterleaved: true
        )
        let wavSpec = AudioConversionSpec(
            outputFormat: .wav,
            sampleRate: .hz16000,
            channels: .stereo,
            bitDepth: .float32
        )
        let restoredRecord = try await service.convert(
            ConversionRequest(
                sourceURL: beRecord.outputURL,
                mediaKind: .rawPCM,
                spec: wavSpec,
                pcmSourceSpec: pcmSourceSpec,
                destinationDirectory: outputDir,
                outputBaseName: "restored_from_be"
            )
        )

        let restoredFile = try AVAudioFile(forReading: restoredRecord.outputURL)
        XCTAssertEqual(restoredFile.length, expectedFrames)
        let peak = try readPeakAmplitude(from: restoredFile)
        XCTAssertEqual(peak, 0.5, accuracy: 0.05)
    }

    func testRawPCMNonInterleavedToWav() async throws {
        let sampleRate = 16_000
        let frameCount = 8_000
        var leftBytes = Data(capacity: frameCount * 2)
        var rightBytes = Data(capacity: frameCount * 2)

        for i in 0..<frameCount {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)
            let sampleL = Int16(max(-1.0, min(1.0, sin(phase) * 0.6)) * Double(Int16.max))
            let sampleR = Int16(max(-1.0, min(1.0, cos(phase) * 0.6)) * Double(Int16.max))
            var leL = sampleL.littleEndian
            var leR = sampleR.littleEndian
            withUnsafeBytes(of: &leL) { leftBytes.append(contentsOf: $0) }
            withUnsafeBytes(of: &leR) { rightBytes.append(contentsOf: $0) }
        }

        let planarURL = sandboxDir.appendingPathComponent("planar.pcm")
        var combined = Data()
        combined.append(leftBytes)
        combined.append(rightBytes)
        try combined.write(to: planarURL)

        let pcmSourceSpec = PCMSourceSpec(
            sampleRate: .hz16000,
            channels: .stereo,
            bitDepth: .int16,
            byteOrder: .littleEndian,
            isInterleaved: false
        )
        let wavSpec = AudioConversionSpec(
            outputFormat: .wav,
            sampleRate: .hz16000,
            channels: .stereo,
            bitDepth: .float32
        )

        let record = try await service.convert(
            ConversionRequest(
                sourceURL: planarURL,
                mediaKind: .rawPCM,
                spec: wavSpec,
                pcmSourceSpec: pcmSourceSpec,
                destinationDirectory: outputDir
            )
        )

        let outputFile = try AVAudioFile(forReading: record.outputURL)
        XCTAssertEqual(outputFile.length, Int64(frameCount))
        let peak = try readPeakAmplitude(from: outputFile)
        XCTAssertEqual(peak, 0.6, accuracy: 0.05)
    }

    // MARK: - Video Extraction & Silent Video

    func testVideoWithAudioExtractsToWav() async throws {
        let movURL = sandboxDir.appendingPathComponent("clip_with_audio.mov")
        try await makeMovieFile(at: movURL, includeAudio: true, durationSeconds: 0.5)

        let spec = AudioConversionSpec(
            outputFormat: .wav,
            sampleRate: .hz44100,
            channels: .mono,
            bitDepth: .int16
        )
        let record = try await service.convert(
            ConversionRequest(
                sourceURL: movURL,
                mediaKind: .video,
                spec: spec,
                destinationDirectory: outputDir
            )
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: record.outputURL.path))
        let outputFile = try AVAudioFile(forReading: record.outputURL)
        XCTAssertGreaterThan(outputFile.length, 0)
        XCTAssertEqual(outputFile.fileFormat.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertEqual(outputFile.fileFormat.channelCount, 1)
    }

    func testSilentVideoThrowsNoAudioTrackFound() async throws {
        let movURL = sandboxDir.appendingPathComponent("silent_video.mov")
        try await makeMovieFile(at: movURL, includeAudio: false, durationSeconds: 0.5)

        let spec = AudioConversionSpec(outputFormat: .wav)
        do {
            _ = try await service.convert(
                ConversionRequest(
                    sourceURL: movURL,
                    mediaKind: .video,
                    spec: spec,
                    destinationDirectory: outputDir
                )
            )
            XCTFail("Expected ConversionError.noAudioTrackFound")
        } catch let error as ConversionError {
            XCTAssertEqual(error, .noAudioTrackFound(fileName: "silent_video.mov"))
        }
    }

    // MARK: - Boundary Errors & Atomic Publish

    func testMissingSourceFileThrowsFileNotFound() async {
        let missingURL = sandboxDir.appendingPathComponent("does_not_exist.wav")
        do {
            _ = try await service.convert(
                ConversionRequest(
                    sourceURL: missingURL,
                    mediaKind: .audio,
                    spec: AudioConversionSpec(),
                    destinationDirectory: outputDir
                )
            )
            XCTFail("Expected ConversionError.fileNotFound")
        } catch let error as ConversionError {
            XCTAssertEqual(error, .fileNotFound(fileName: "does_not_exist.wav"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testEmptyFileThrowsEmptyAudioFile() async throws {
        let emptyURL = sandboxDir.appendingPathComponent("empty.wav")
        FileManager.default.createFile(atPath: emptyURL.path, contents: Data())

        do {
            _ = try await service.convert(
                ConversionRequest(
                    sourceURL: emptyURL,
                    mediaKind: .audio,
                    spec: AudioConversionSpec(),
                    destinationDirectory: outputDir
                )
            )
            XCTFail("Expected ConversionError.emptyAudioFile")
        } catch let error as ConversionError {
            XCTAssertEqual(error, .emptyAudioFile(fileName: "empty.wav"))
        }
    }

    func testRawPCMWithoutSourceSpecThrowsMissingPCMSourceSpec() async throws {
        let pcmURL = sandboxDir.appendingPathComponent("unknown.pcm")
        try Data(repeating: 1, count: 64).write(to: pcmURL)

        do {
            _ = try await service.convert(
                ConversionRequest(
                    sourceURL: pcmURL,
                    mediaKind: .rawPCM,
                    spec: AudioConversionSpec(),
                    pcmSourceSpec: nil,
                    destinationDirectory: outputDir
                )
            )
            XCTFail("Expected ConversionError.missingPCMSourceSpec")
        } catch let error as ConversionError {
            XCTAssertEqual(error, .missingPCMSourceSpec)
        }
    }

    func testPreCancelledTaskThrowsCancelledAndLeavesNoOutput() async throws {
        let sourceURL = sandboxDir.appendingPathComponent("cancel_me.wav")
        try makeSineWaveFile(
            at: sourceURL,
            sampleRate: 44_100,
            channels: 2,
            durationSeconds: 0.5,
            frequency: 440,
            amplitude: 0.5
        )

        let task = Task { [service, sourceURL, outputDir] in
            try await service.convert(
                ConversionRequest(
                    sourceURL: sourceURL,
                    mediaKind: .audio,
                    spec: AudioConversionSpec(outputFormat: .wav),
                    destinationDirectory: outputDir
                )
            )
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected ConversionError.cancelled")
        } catch let error as ConversionError {
            XCTAssertEqual(error, .cancelled)
        } catch is CancellationError {
            // 亦接受系统层取消
        }

        let exportedFiles = try FileManager.default.contentsOfDirectory(atPath: outputDir.path)
        XCTAssertTrue(exportedFiles.isEmpty)
    }

    func testDuplicateFilenameCreatesUniqueOutput() async throws {
        let sourceURL = sandboxDir.appendingPathComponent("dup.wav")
        try makeSineWaveFile(
            at: sourceURL,
            sampleRate: 16_000,
            channels: 1,
            durationSeconds: 0.2,
            frequency: 440,
            amplitude: 0.5
        )

        let request = ConversionRequest(
            sourceURL: sourceURL,
            mediaKind: .audio,
            spec: AudioConversionSpec(outputFormat: .wav, sampleRate: .hz16000, channels: .mono, bitDepth: .int16),
            destinationDirectory: outputDir,
            outputBaseName: "same_name"
        )

        let first = try await service.convert(request)
        let second = try await service.convert(request)

        XCTAssertEqual(first.outputFileName, "same_name.wav")
        XCTAssertEqual(second.outputFileName, "same_name_1.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.outputURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.outputURL.path))
    }

    // MARK: - Helpers

    private func makeSineWaveFile(
        at url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        durationSeconds: Double,
        frequency: Double,
        amplitude: Float
    ) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ) else {
            throw NSError(domain: "TestError", code: 1)
        }
        let totalFrames = AVAudioFrameCount((sampleRate * durationSeconds).rounded())
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames) else {
            throw NSError(domain: "TestError", code: 2)
        }
        buffer.frameLength = totalFrames

        if let channelData = buffer.floatChannelData {
            for frame in 0..<Int(totalFrames) {
                let sample = amplitude * sin(Float(2.0 * Double.pi * frequency * Double(frame) / sampleRate))
                for ch in 0..<Int(channels) {
                    channelData[ch][frame] = sample
                }
            }
        }

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private func readPeakAmplitude(from file: AVAudioFile) throws -> Float {
        file.framePosition = 0
        let capacity: AVAudioFrameCount = 4096
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else {
            return 0
        }
        var peak: Float = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: capacity)
            if buffer.frameLength == 0 { break }
            if let channelData = buffer.floatChannelData {
                for ch in 0..<Int(buffer.format.channelCount) {
                    for i in 0..<Int(buffer.frameLength) {
                        peak = max(peak, abs(channelData[ch][i]))
                    }
                }
            }
        }
        return peak
    }

    private func makeMovieFile(at url: URL, includeAudio: Bool, durationSeconds: Double) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64
            ]
        )
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            writer.add(input)
            audioInput = input
        }

        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let fps = 10
        let totalVideoFrames = max(1, Int((durationSeconds * Double(fps)).rounded()))
        for idx in 0..<totalVideoFrames {
            while !videoInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32ARGB, nil, &pixelBuffer)
            if let pixelBuffer {
                adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: Int64(idx), timescale: Int32(fps)))
            }
        }
        videoInput.markAsFinished()

        if let audioInput {
            let sampleRate = 44_100
            let totalAudioFrames = Int((durationSeconds * Double(sampleRate)).rounded())
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Double(sampleRate),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 2,
                mFramesPerPacket: 1,
                mBytesPerFrame: 2,
                mChannelsPerFrame: 1,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            var formatDesc: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDesc
            )

            if let formatDesc {
                let byteCount = totalAudioFrames * 2
                var samples = [Int16](repeating: 0, count: totalAudioFrames)
                for i in 0..<totalAudioFrames {
                    let phase = 2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)
                    samples[i] = Int16(sin(phase) * 12_000.0)
                }

                var blockBuffer: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault,
                    memoryBlock: nil,
                    blockLength: byteCount,
                    blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil,
                    offsetToData: 0,
                    dataLength: byteCount,
                    flags: 0,
                    blockBufferOut: &blockBuffer
                )
                if let blockBuffer {
                    samples.withUnsafeBytes { rawBytes in
                        if let base = rawBytes.baseAddress {
                            CMBlockBufferReplaceDataBytes(
                                with: base,
                                blockBuffer: blockBuffer,
                                offsetIntoDestination: 0,
                                dataLength: byteCount
                            )
                        }
                    }

                    var timing = CMSampleTimingInfo(
                        duration: CMTime(value: 1, timescale: Int32(sampleRate)),
                        presentationTimeStamp: .zero,
                        decodeTimeStamp: .invalid
                    )
                    var sampleBuffer: CMSampleBuffer?
                    CMSampleBufferCreateReady(
                        allocator: kCFAllocatorDefault,
                        dataBuffer: blockBuffer,
                        formatDescription: formatDesc,
                        sampleCount: totalAudioFrames,
                        sampleTimingEntryCount: 1,
                        sampleTimingArray: &timing,
                        sampleSizeEntryCount: 0,
                        sampleSizeArray: nil,
                        sampleBufferOut: &sampleBuffer
                    )
                    if let sampleBuffer {
                        while !audioInput.isReadyForMoreMediaData {
                            try await Task.sleep(nanoseconds: 5_000_000)
                        }
                        audioInput.append(sampleBuffer)
                    }
                }
            }
            audioInput.markAsFinished()
        }

        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "TestError", code: 3)
        }
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ConversionProgress] = []

    func append(_ progress: ConversionProgress) {
        lock.lock()
        items.append(progress)
        lock.unlock()
    }

    func snapshot() -> [ConversionProgress] {
        lock.lock()
        let copy = items
        lock.unlock()
        return copy
    }
}
