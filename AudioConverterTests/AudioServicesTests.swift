import AVFoundation
import XCTest
@testable import AudioConverter

final class AudioServicesTests: XCTestCase {
    private var sandboxDir: URL!
    private var exportsDir: URL!
    private var tempDir: URL!
    private var historyURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandboxDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioServicesTests-\(UUID().uuidString)", isDirectory: true)
        exportsDir = sandboxDir.appendingPathComponent("Exports", isDirectory: true)
        tempDir = sandboxDir.appendingPathComponent("Temp", isDirectory: true)
        historyURL = sandboxDir.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let sandboxDir {
            try? FileManager.default.removeItem(at: sandboxDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - AudioMetadataService

    func testDetectMediaKind() {
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.wav")), .audio)
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.mp3")), .audio)
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.m4a")), .audio)
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.caf")), .audio)
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.pcm")), .rawPCM)
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.raw")), .rawPCM)
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.mov")), .video)
        XCTAssertEqual(AudioMetadataService.detectMediaKind(for: URL(fileURLWithPath: "/a/test.mp4")), .video)
    }

    func testExtractMetadataForWav() async throws {
        let wavURL = sandboxDir.appendingPathComponent("meta.wav")
        try makeSineWaveFile(
            at: wavURL,
            sampleRate: 44_100,
            channels: 2,
            durationSeconds: 0.5,
            amplitude: 0.5
        )

        let service = AudioMetadataService()
        let metadata = try await service.extractMetadata(from: wavURL)

        XCTAssertEqual(metadata.mediaKind, .audio)
        XCTAssertEqual(metadata.sourceFormatDescription, "WAV")
        XCTAssertEqual(metadata.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertEqual(metadata.channelCount, 2)
        XCTAssertEqual(metadata.durationSeconds, 0.5, accuracy: 0.02)
        XCTAssertEqual(metadata.totalFrames, 22_050)
        XCTAssertGreaterThan(metadata.fileSizeBytes, 0)
    }

    func testExtractMetadataForRawPCM() async throws {
        let pcmURL = sandboxDir.appendingPathComponent("raw.pcm")
        let frames = 16_000
        try Data(repeating: 0x01, count: frames * 2).write(to: pcmURL)

        let spec = PCMSourceSpec(
            sampleRate: .hz16000,
            channels: .mono,
            bitDepth: .int16,
            byteOrder: .littleEndian,
            isInterleaved: true
        )
        let service = AudioMetadataService()
        let metadata = try await service.extractMetadata(from: pcmURL, pcmSourceSpec: spec)

        XCTAssertEqual(metadata.mediaKind, .rawPCM)
        XCTAssertEqual(metadata.sourceFormatDescription, "Raw PCM")
        XCTAssertEqual(metadata.totalFrames, Int64(frames))
        XCTAssertEqual(metadata.durationSeconds, 1.0, accuracy: 0.001)
        XCTAssertEqual(metadata.bitDepth, 16)
    }

    func testExtractMetadataBoundaryErrors() async {
        let service = AudioMetadataService()
        let missingURL = sandboxDir.appendingPathComponent("missing.wav")
        do {
            _ = try await service.extractMetadata(from: missingURL)
            XCTFail("Expected fileNotFound")
        } catch let error as ConversionError {
            XCTAssertEqual(error, .fileNotFound(fileName: "missing.wav"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let emptyURL = sandboxDir.appendingPathComponent("empty.wav")
        FileManager.default.createFile(atPath: emptyURL.path, contents: Data())
        do {
            _ = try await service.extractMetadata(from: emptyURL)
            XCTFail("Expected emptyAudioFile")
        } catch let error as ConversionError {
            XCTAssertEqual(error, .emptyAudioFile(fileName: "empty.wav"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSampleWaveformForWavAndRawPCM() async throws {
        let wavURL = sandboxDir.appendingPathComponent("wave.wav")
        try makeSineWaveFile(
            at: wavURL,
            sampleRate: 16_000,
            channels: 1,
            durationSeconds: 0.5,
            amplitude: 0.7
        )

        let service = AudioMetadataService()
        let wavSamples = await service.sampleWaveform(from: wavURL, mediaKind: .audio, bucketCount: 32)
        XCTAssertEqual(wavSamples.count, 32)
        XCTAssertTrue(wavSamples.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertEqual(wavSamples.max() ?? 0, 1.0, accuracy: 0.01)

        // Raw PCM waveform
        let pcmURL = sandboxDir.appendingPathComponent("wave.pcm")
        var data = Data()
        for i in 0..<8_000 {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / 16_000.0
            var sample = Int16(sin(phase) * 16_000.0).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        try data.write(to: pcmURL)
        let pcmSamples = await service.sampleWaveform(
            from: pcmURL,
            mediaKind: .rawPCM,
            pcmSourceSpec: PCMSourceSpec(sampleRate: .hz16000, channels: .mono, bitDepth: .int16),
            bucketCount: 24
        )
        XCTAssertEqual(pcmSamples.count, 24)
        XCTAssertEqual(pcmSamples.max() ?? 0, 1.0, accuracy: 0.01)
    }

    // MARK: - FileStorageService

    func testHistorySaveLoadPruneDeleteAndClear() async throws {
        let storage = FileStorageService(
            exportsDirectory: exportsDir,
            tempDirectory: tempDir,
            historyFileURL: historyURL
        )

        let fileA = exportsDir.appendingPathComponent("a.wav")
        let fileB = exportsDir.appendingPathComponent("b.wav")
        try Data(repeating: 1, count: 100).write(to: fileA)
        try Data(repeating: 2, count: 250).write(to: fileB)

        let recA = ConversionRecord(
            createdAt: Date(timeIntervalSince1970: 100),
            sourceFileName: "srcA.mp3",
            outputURL: fileA,
            outputFileName: "a.wav",
            outputFileSizeBytes: 100,
            durationSeconds: 1.0,
            spec: AudioConversionSpec()
        )
        let recB = ConversionRecord(
            createdAt: Date(timeIntervalSince1970: 200),
            sourceFileName: "srcB.mp3",
            outputURL: fileB,
            outputFileName: "b.wav",
            outputFileSizeBytes: 250,
            durationSeconds: 2.0,
            spec: AudioConversionSpec()
        )

        try await storage.saveRecord(recA)
        try await storage.saveRecord(recB)

        let loaded = await storage.loadHistory()
        XCTAssertEqual(loaded.map(\.outputFileName), ["b.wav", "a.wav"])

        let sizeBefore = await storage.totalExportsSizeBytes()
        XCTAssertEqual(sizeBefore, 350)

        // 删除底层文件后应自动修剪过期记录
        try FileManager.default.removeItem(at: fileA)
        let pruned = await storage.loadHistory()
        XCTAssertEqual(pruned.map(\.outputFileName), ["b.wav"])

        try await storage.deleteRecord(recB)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileB.path))
        let afterDelete = await storage.loadHistory()
        XCTAssertTrue(afterDelete.isEmpty)

        let fileC = exportsDir.appendingPathComponent("c.wav")
        try Data(repeating: 3, count: 40).write(to: fileC)
        try await storage.clearAllExports()
        let remaining = try FileManager.default.contentsOfDirectory(atPath: exportsDir.path)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testCleanupTempAndImportExternalFile() async throws {
        let storage = FileStorageService(
            exportsDirectory: exportsDir,
            tempDirectory: tempDir,
            historyFileURL: historyURL
        )

        let stale = tempDir.appendingPathComponent("stale.tmp")
        try Data(repeating: 0, count: 16).write(to: stale)
        let removedCount = await storage.cleanupTemporaryFiles()
        XCTAssertEqual(removedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))

        let external = sandboxDir.appendingPathComponent("external_audio.wav")
        try Data(repeating: 9, count: 128).write(to: external)
        let importedURL = try await storage.importExternalFile(from: external)
        XCTAssertEqual(importedURL.lastPathComponent, "external_audio.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedURL.path))
        XCTAssertNotEqual(importedURL.path, external.path)
    }

    // MARK: - AudioPlayerService

    @MainActor
    func testAudioPlayerServicePlayabilityAndIdleState() {
        XCTAssertTrue(AudioPlayerService.isPlayableDirectly(url: URL(fileURLWithPath: "/a.wav"), mediaKind: .audio))
        XCTAssertTrue(AudioPlayerService.isPlayableDirectly(url: URL(fileURLWithPath: "/a.m4a"), mediaKind: .audio))
        XCTAssertFalse(AudioPlayerService.isPlayableDirectly(url: URL(fileURLWithPath: "/a.pcm"), mediaKind: .rawPCM))
        XCTAssertFalse(AudioPlayerService.isPlayableDirectly(url: URL(fileURLWithPath: "/a.mov"), mediaKind: .video))

        let player = AudioPlayerService()
        XCTAssertFalse(player.isPlaying)
        XCTAssertNil(player.currentlyPlayingURL)
        XCTAssertEqual(player.currentTime, 0)
        XCTAssertEqual(player.duration, 0)
        player.stop()
        XCTAssertFalse(player.isPlaying)
    }

    // MARK: - Helpers

    private func makeSineWaveFile(
        at url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        durationSeconds: Double,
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
                let sample = amplitude * sin(Float(2.0 * Double.pi * 440.0 * Double(frame) / sampleRate))
                for ch in 0..<Int(channels) {
                    channelData[ch][frame] = sample
                }
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
