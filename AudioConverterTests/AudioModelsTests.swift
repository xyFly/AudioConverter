import AVFoundation
import XCTest
@testable import AudioConverter

final class AudioModelsTests: XCTestCase {
    func testSampleRateNearest() {
        XCTAssertEqual(AudioSampleRate.nearest(to: 44_100), .hz44100)
        XCTAssertEqual(AudioSampleRate.nearest(to: 47_900), .hz48000)
        XCTAssertEqual(AudioSampleRate.nearest(to: 11_025), .hz8000)
        XCTAssertEqual(AudioSampleRate.nearest(to: 23_000), .hz22050)
        XCTAssertEqual(AudioSampleRate.nearest(to: 0), .hz44100)
        XCTAssertEqual(AudioSampleRate.nearest(to: .nan), .hz44100)
    }

    func testPCMSourceSpecASBDInterleavedInt16LittleEndian() throws {
        let spec = PCMSourceSpec(
            sampleRate: .hz48000,
            channels: .stereo,
            bitDepth: .int16,
            byteOrder: .littleEndian,
            isInterleaved: true
        )
        let format = try spec.makeAVAudioFormat()
        let asbd = format.streamDescription.pointee

        XCTAssertEqual(asbd.mSampleRate, 48_000)
        XCTAssertEqual(asbd.mFormatID, kAudioFormatLinearPCM)
        XCTAssertEqual(asbd.mChannelsPerFrame, 2)
        XCTAssertEqual(asbd.mBitsPerChannel, 16)
        XCTAssertEqual(asbd.mBytesPerFrame, 4)
        XCTAssertEqual(asbd.mBytesPerPacket, 4)
        XCTAssertEqual(asbd.mFramesPerPacket, 1)
        XCTAssertNotEqual(asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger, 0)
        XCTAssertEqual(asbd.mFormatFlags & kAudioFormatFlagIsFloat, 0)
        XCTAssertEqual(asbd.mFormatFlags & kAudioFormatFlagIsBigEndian, 0)
        XCTAssertEqual(asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved, 0)
        XCTAssertEqual(spec.bytesPerFrame, 4)
    }

    func testPCMSourceSpecASBDNonInterleavedFloat32BigEndian() throws {
        let spec = PCMSourceSpec(
            sampleRate: .hz44100,
            channels: .stereo,
            bitDepth: .float32,
            byteOrder: .bigEndian,
            isInterleaved: false
        )
        let format = try spec.makeAVAudioFormat()
        let asbd = format.streamDescription.pointee

        XCTAssertEqual(asbd.mSampleRate, 44_100)
        XCTAssertEqual(asbd.mChannelsPerFrame, 2)
        XCTAssertEqual(asbd.mBitsPerChannel, 32)
        XCTAssertEqual(asbd.mBytesPerFrame, 4)
        XCTAssertEqual(asbd.mBytesPerPacket, 4)
        XCTAssertNotEqual(asbd.mFormatFlags & kAudioFormatFlagIsFloat, 0)
        XCTAssertNotEqual(asbd.mFormatFlags & kAudioFormatFlagIsBigEndian, 0)
        XCTAssertNotEqual(asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved, 0)
    }

    func testEffectiveAACBitRateClamping() {
        let lowMono = AudioConversionSpec(
            outputFormat: .m4a,
            sampleRate: .hz8000,
            channels: .mono,
            aacBitRate: 192_000
        )
        XCTAssertEqual(lowMono.effectiveAACBitRate, 32_000)

        let tooLowMono = AudioConversionSpec(
            outputFormat: .m4a,
            sampleRate: .hz44100,
            channels: .mono,
            aacBitRate: 4_000
        )
        XCTAssertEqual(tooLowMono.effectiveAACBitRate, 16_000)

        let lowStereo = AudioConversionSpec(
            outputFormat: .m4a,
            sampleRate: .hz8000,
            channels: .stereo,
            aacBitRate: 192_000
        )
        XCTAssertEqual(lowStereo.effectiveAACBitRate, 64_000)

        let highStereo = AudioConversionSpec(
            outputFormat: .m4a,
            sampleRate: .hz48000,
            channels: .stereo,
            aacBitRate: 512_000
        )
        XCTAssertEqual(highStereo.effectiveAACBitRate, 320_000)

        let normalStereo = AudioConversionSpec(
            outputFormat: .m4a,
            sampleRate: .hz44100,
            channels: .stereo,
            aacBitRate: 192_000
        )
        XCTAssertEqual(normalStereo.effectiveAACBitRate, 192_000)
    }

    func testTargetPCMFormatAndOutputFileSettings() throws {
        let wavSpec = AudioConversionSpec(
            outputFormat: .wav,
            sampleRate: .hz44100,
            channels: .stereo,
            bitDepth: .int16
        )
        let wavFormat = try wavSpec.makeTargetPCMFormat()
        XCTAssertEqual(wavFormat.commonFormat, .pcmFormatInt16)
        XCTAssertTrue(wavFormat.isInterleaved)
        let wavSettings = wavSpec.makeOutputFileSettings()
        XCTAssertEqual(wavSettings[AVFormatIDKey] as? AudioFormatID, kAudioFormatLinearPCM)
        XCTAssertEqual(wavSettings[AVLinearPCMBitDepthKey] as? Int, 16)
        XCTAssertEqual(wavSettings[AVLinearPCMIsFloatKey] as? Bool, false)
        XCTAssertEqual(wavSettings[AVLinearPCMIsBigEndianKey] as? Bool, false)

        let m4aSpec = AudioConversionSpec(
            outputFormat: .m4a,
            sampleRate: .hz48000,
            channels: .mono,
            aacBitRate: 128_000
        )
        let m4aFormat = try m4aSpec.makeTargetPCMFormat()
        XCTAssertEqual(m4aFormat.commonFormat, .pcmFormatFloat32)
        XCTAssertFalse(m4aFormat.isInterleaved)
        let m4aSettings = m4aSpec.makeOutputFileSettings()
        XCTAssertEqual(m4aSettings[AVFormatIDKey] as? AudioFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(m4aSettings[AVEncoderBitRateKey] as? Int, 128_000)

        let pcmSpec = AudioConversionSpec(
            outputFormat: .pcm,
            sampleRate: .hz16000,
            channels: .mono,
            bitDepth: .int16,
            pcmByteOrder: .bigEndian
        )
        let pcmFormat = try pcmSpec.makeTargetPCMFormat()
        XCTAssertNotEqual(pcmFormat.streamDescription.pointee.mFormatFlags & kAudioFormatFlagIsBigEndian, 0)
        XCTAssertTrue(pcmSpec.makeOutputFileSettings().isEmpty)
    }

    func testAudioMetadataFormatting() {
        let metadata = AudioMetadata(
            fileURL: URL(fileURLWithPath: "/tmp/sample.wav"),
            fileName: "sample.wav",
            fileSizeBytes: 1_048_576,
            durationSeconds: 3665,
            sourceFormatDescription: "WAV",
            mediaKind: .audio,
            sampleRate: 44_100,
            channelCount: 2,
            bitDepth: 16
        )
        XCTAssertEqual(metadata.formattedDuration, "1:01:05")
        XCTAssertEqual(metadata.formattedSampleRate, "44.1 kHz")
        XCTAssertEqual(metadata.formattedChannels, "立体声")
        XCTAssertTrue(metadata.summaryLine.contains("WAV"))
        XCTAssertTrue(metadata.summaryLine.contains("16-bit"))
    }

    func testConversionProgressClamping() {
        let over = ConversionProgress(fractionCompleted: 1.5, processedFrames: 100, totalFrames: 100, stage: .finalizing)
        XCTAssertEqual(over.fractionCompleted, 1.0)

        let under = ConversionProgress(fractionCompleted: -0.2, processedFrames: -5, totalFrames: -1, stage: .preparing)
        XCTAssertEqual(under.fractionCompleted, 0.0)
        XCTAssertEqual(under.processedFrames, 0)
        XCTAssertEqual(under.totalFrames, 0)

        let nan = ConversionProgress(fractionCompleted: .nan, processedFrames: 10, stage: .converting)
        XCTAssertEqual(nan.fractionCompleted, 0.0)
    }

    func testConversionErrorDescriptions() {
        XCTAssertTrue(ConversionError.cancelled.isCancellation)
        XCTAssertFalse(ConversionError.missingPCMSourceSpec.isCancellation)
        XCTAssertNotNil(ConversionError.insufficientDiskSpace(requiredBytes: 1024, availableBytes: 512).errorDescription)
        XCTAssertNotNil(ConversionError.emptyAudioFile(fileName: "a.wav").recoverySuggestion)
    }

    func testConversionPresetsValidity() {
        for preset in ConversionPreset.allCases {
            XCTAssertNoThrow(try preset.spec.validate())
            XCTAssertFalse(preset.title.isEmpty)
            XCTAssertFalse(preset.subtitle.isEmpty)
        }
        XCTAssertEqual(ConversionPreset.voice16k.spec.outputFormat, .wav)
        XCTAssertEqual(ConversionPreset.voice16k.spec.sampleRate, .hz16000)
        XCTAssertEqual(ConversionPreset.voice16k.spec.channels, .mono)
        XCTAssertEqual(ConversionPreset.voice16k.spec.bitDepth, .int16)

        XCTAssertEqual(ConversionPreset.podcastM4A.spec.outputFormat, .m4a)
        XCTAssertEqual(ConversionPreset.podcastM4A.spec.sampleRate, .hz44100)
        XCTAssertEqual(ConversionPreset.podcastM4A.spec.effectiveAACBitRate, 128_000)

        XCTAssertEqual(ConversionPreset.lossless48k.spec.outputFormat, .wav)
        XCTAssertEqual(ConversionPreset.lossless48k.spec.sampleRate, .hz48000)
        XCTAssertEqual(ConversionPreset.lossless48k.spec.bitDepth, .float32)
    }

    @MainActor
    func testViewModelPersistsAndRestoresConversionSpec() {
        let suiteName = "AudioConverterTests.SpecPersistence.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm1 = AudioConverterViewModel(userDefaults: defaults)
        vm1.applyPreset(.podcastM4A)

        let vm2 = AudioConverterViewModel(userDefaults: defaults)
        XCTAssertEqual(vm2.conversionSpec, ConversionPreset.podcastM4A.spec)
    }
}
