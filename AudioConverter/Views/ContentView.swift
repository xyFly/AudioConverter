import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Low-memory Photos Video Transferable

struct PickedVideoFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let fm = FileManager.default
            let folder = fm.temporaryDirectory
                .appendingPathComponent(AppConstants.tempDirectoryName, isDirectory: true)
                .appendingPathComponent("Imports", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)

            let fileName = received.file.lastPathComponent.isEmpty ? "video.mov" : received.file.lastPathComponent
            let destination = folder.appendingPathComponent(fileName)
            try fm.copyItem(at: received.file, to: destination)
            return PickedVideoFile(url: destination)
        }
    }
}

struct PendingRawPCMItem: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let fileName: String
    let fileSizeBytes: Int64
}

// MARK: - Main ViewModel

@MainActor
final class AudioConverterViewModel: ObservableObject {
    let playerService = AudioPlayerService()

    @Published var selectedTab: Int = 0
    @Published private(set) var sourceMetadata: AudioMetadata?
    @Published var sourcePCMSpec: PCMSourceSpec = PCMSourceSpec()
    @Published private(set) var waveformSamples: [Float] = []
    @Published private(set) var isLoadingSource: Bool = false

    @Published var conversionSpec: AudioConversionSpec = AudioConversionSpec() {
        didSet {
            guard !isRestoringSpec else { return }
            persistConversionSpec()
        }
    }
    @Published var customOutputName: String = ""

    @Published private(set) var isConverting: Bool = false
    @Published private(set) var conversionProgress: ConversionProgress?
    @Published private(set) var latestRecord: ConversionRecord?

    @Published private(set) var historyRecords: [ConversionRecord] = []
    @Published private(set) var totalExportsSizeBytes: Int64 = 0

    @Published var pendingRawPCMItem: PendingRawPCMItem?
    @Published var alertTitle: String = ""
    @Published var alertMessage: String?

    private let conversionService = AudioConversionService()
    private let metadataService = AudioMetadataService()
    private let storageService = FileStorageService()
    private let userDefaults: UserDefaults
    private var isRestoringSpec = false

    private var conversionTask: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?
    private var didBootstrap = false

    static let aacBitRatePresets: [Int] = [64_000, 128_000, 192_000, 256_000, 320_000]

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        if let savedSpec = Self.loadSavedConversionSpec(from: userDefaults) {
            isRestoringSpec = true
            self.conversionSpec = savedSpec
            isRestoringSpec = false
        }
    }

    func applyPreset(_ preset: ConversionPreset) {
        conversionSpec = preset.spec
    }

    private func persistConversionSpec() {
        guard let data = try? JSONEncoder().encode(conversionSpec) else { return }
        userDefaults.set(data, forKey: AppConstants.lastConversionSpecDefaultsKey)
    }

    private static func loadSavedConversionSpec(from defaults: UserDefaults) -> AudioConversionSpec? {
        guard let data = defaults.data(forKey: AppConstants.lastConversionSpecDefaultsKey),
              let spec = try? JSONDecoder().decode(AudioConversionSpec.self, from: data),
              (try? spec.validate()) != nil else {
            return nil
        }
        return spec
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        if sourceMetadata == nil && pendingRawPCMItem == nil && !isLoadingSource {
            _ = await storageService.cleanupTemporaryFiles()
        }
        await reloadHistory()
    }

    func reloadHistory() async {
        let records = await storageService.loadHistory()
        let size = await storageService.totalExportsSizeBytes()
        historyRecords = records
        totalExportsSizeBytes = size
    }

    func handleIncomingFileURL(_ url: URL) {
        selectedTab = 0
        isLoadingSource = true
        Task { [weak self] in
            guard let self else { return }
            do {
                if url.scheme?.lowercased() == AppConstants.urlScheme {
                    let (sharedFileURL, sharedFolderURL) = try Self.resolveAppGroupImportURL(from: url)
                    let importedURL = try await self.storageService.importExternalFile(from: sharedFileURL)
                    try? FileManager.default.removeItem(at: sharedFolderURL)
                    await self.loadImportedSource(url: importedURL)
                } else {
                    let importedURL = try await self.storageService.importExternalFile(from: url)
                    await self.loadImportedSource(url: importedURL)
                }
            } catch {
                self.isLoadingSource = false
                self.presentError(title: "导入失败", error: error)
            }
        }
    }

    private static func resolveAppGroupImportURL(from url: URL) throws -> (fileURL: URL, folderURL: URL) {
        guard url.host?.lowercased() == "import",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let idValue = components.queryItems?.first(where: { $0.name == "id" })?.value,
              let fileName = components.queryItems?.first(where: { $0.name == "name" })?.value,
              !idValue.isEmpty,
              !fileName.isEmpty else {
            throw ConversionError.readFailed(detail: "共享链接参数无效。")
        }

        let safeID = URL(fileURLWithPath: idValue).lastPathComponent
        let safeFileName = URL(fileURLWithPath: fileName).lastPathComponent

        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppConstants.appGroupIdentifier
        ) else {
            throw ConversionError.fileAccessDenied(fileName: safeFileName)
        }

        let folderURL = containerURL
            .appendingPathComponent(AppConstants.sharedImportsDirectoryName, isDirectory: true)
            .appendingPathComponent(safeID, isDirectory: true)
        let fileURL = folderURL.appendingPathComponent(safeFileName)
        return (fileURL, folderURL)
    }

    func handleSelectedPhotoItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        selectedTab = 0
        isLoadingSource = true
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let picked = try await item.loadTransferable(type: PickedVideoFile.self) else {
                    self.isLoadingSource = false
                    self.presentMessage(title: "导入失败", message: "无法读取所选视频文件。")
                    return
                }
                await self.loadImportedSource(url: picked.url)
            } catch {
                self.isLoadingSource = false
                self.presentError(title: "读取相册视频失败", error: error)
            }
        }
    }

    func confirmRawPCMSpec(_ spec: PCMSourceSpec) {
        guard let pending = pendingRawPCMItem else { return }
        pendingRawPCMItem = nil
        sourcePCMSpec = spec
        isLoadingSource = true

        Task { [weak self] in
            guard let self else { return }
            await self.finishLoadingMetadata(url: pending.url, pcmSpec: spec)
        }
    }

    func editCurrentRawPCMSpec() {
        guard let metadata = sourceMetadata, metadata.mediaKind == .rawPCM else { return }
        pendingRawPCMItem = PendingRawPCMItem(
            url: metadata.fileURL,
            fileName: metadata.fileName,
            fileSizeBytes: metadata.fileSizeBytes
        )
    }

    func cancelPendingRawPCM() {
        pendingRawPCMItem = nil
        isLoadingSource = false
    }

    func startConversion() {
        guard let metadata = sourceMetadata, !isConverting else { return }
        playerService.stop()

        let trimmedName = customOutputName.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ConversionRequest(
            sourceURL: metadata.fileURL,
            mediaKind: metadata.mediaKind,
            spec: conversionSpec,
            pcmSourceSpec: metadata.mediaKind == .rawPCM ? sourcePCMSpec : nil,
            destinationDirectory: nil,
            outputBaseName: trimmedName.isEmpty ? nil : trimmedName
        )

        isConverting = true
        conversionProgress = ConversionProgress(fractionCompleted: 0, processedFrames: 0, stage: .preparing)

        let service = conversionService
        let storage = storageService
        let onProgress: @Sendable (ConversionProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.isConverting else { return }
                self.conversionProgress = progress
            }
        }

        conversionTask = Task { [weak self] in
            do {
                let record = try await service.convert(request, onProgress: onProgress)
                try await storage.saveRecord(record)
                guard let self else { return }
                self.latestRecord = record
                self.isConverting = false
                self.conversionProgress = nil
                self.conversionTask = nil
                await self.reloadHistory()
            } catch let error as ConversionError where error.isCancellation {
                guard let self else { return }
                self.isConverting = false
                self.conversionProgress = nil
                self.conversionTask = nil
            } catch is CancellationError {
                guard let self else { return }
                self.isConverting = false
                self.conversionProgress = nil
                self.conversionTask = nil
            } catch {
                guard let self else { return }
                self.isConverting = false
                self.conversionProgress = nil
                self.conversionTask = nil
                self.presentError(title: "转换失败", error: error)
            }
        }
    }

    func cancelConversion() {
        conversionTask?.cancel()
    }

    func deleteHistoryRecord(_ record: ConversionRecord) {
        if playerService.currentlyPlayingURL == record.outputURL {
            playerService.stop()
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.storageService.deleteRecord(record)
                if self.latestRecord?.id == record.id {
                    self.latestRecord = nil
                }
                await self.reloadHistory()
            } catch {
                self.presentError(title: "删除失败", error: error)
            }
        }
    }

    func clearAllHistory() {
        playerService.stop()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.storageService.clearAllExports()
                self.latestRecord = nil
                await self.reloadHistory()
            } catch {
                self.presentError(title: "清空失败", error: error)
            }
        }
    }

    func presentError(title: String, error: Error) {
        alertTitle = title
        if let conversionError = error as? ConversionError {
            var message = conversionError.errorDescription ?? error.localizedDescription
            if let recovery = conversionError.recoverySuggestion {
                message += "\n\(recovery)"
            }
            alertMessage = message
        } else {
            alertMessage = error.localizedDescription
        }
    }

    func presentMessage(title: String, message: String) {
        alertTitle = title
        alertMessage = message
    }

    // MARK: - Private Loading

    private func loadImportedSource(url: URL) async {
        if let currentURL = sourceMetadata?.fileURL, playerService.currentlyPlayingURL == currentURL {
            playerService.stop()
        }

        let mediaKind = AudioMetadataService.detectMediaKind(for: url)
        if mediaKind == .rawPCM {
            let fileSize = await Task.detached(priority: .userInitiated) { () -> Int64 in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey])
                if let size = values?.fileSize { return Int64(size) }
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            }.value

            isLoadingSource = false
            guard fileSize > 0 else {
                presentError(title: "文件为空", error: ConversionError.emptyAudioFile(fileName: url.lastPathComponent))
                return
            }

            pendingRawPCMItem = PendingRawPCMItem(
                url: url,
                fileName: url.lastPathComponent,
                fileSizeBytes: fileSize
            )
            return
        }

        await finishLoadingMetadata(url: url, pcmSpec: nil)
    }

    private func finishLoadingMetadata(url: URL, pcmSpec: PCMSourceSpec?) async {
        waveformTask?.cancel()
        do {
            let metadata = try await metadataService.extractMetadata(from: url, pcmSourceSpec: pcmSpec)
            sourceMetadata = metadata
            latestRecord = nil
            waveformSamples = []

            customOutputName = url.deletingPathExtension().lastPathComponent
            isLoadingSource = false

            waveformTask = Task { [weak self] in
                guard let self else { return }
                let samples = await self.metadataService.sampleWaveform(
                    from: url,
                    mediaKind: metadata.mediaKind,
                    pcmSourceSpec: pcmSpec,
                    bucketCount: 48
                )
                guard !Task.isCancelled else { return }
                self.waveformSamples = samples
            }
        } catch {
            isLoadingSource = false
            presentError(title: "解析失败", error: error)
        }
    }
}

// MARK: - Root TabView

struct ContentView: View {
    @ObservedObject var viewModel: AudioConverterViewModel

    init(viewModel: AudioConverterViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        TabView(selection: $viewModel.selectedTab) {
            NavigationStack {
                ConverterWorkbenchView(viewModel: viewModel)
            }
            .tabItem {
                Label("转换", systemImage: "waveform.badge.magnifyingglass")
            }
            .tag(0)

            NavigationStack {
                HistoryListView(
                    records: viewModel.historyRecords,
                    totalSizeBytes: viewModel.totalExportsSizeBytes,
                    playerService: viewModel.playerService,
                    onDelete: { record in viewModel.deleteHistoryRecord(record) },
                    onClearAll: { viewModel.clearAllHistory() },
                    onRefresh: { await viewModel.reloadHistory() }
                )
            }
            .tabItem {
                Label("历史", systemImage: "clock.arrow.circlepath")
            }
            .badge(viewModel.historyRecords.count)
            .tag(1)
        }
        .sheet(item: $viewModel.pendingRawPCMItem) { item in
            PCMSourceConfigSheet(
                fileName: item.fileName,
                fileSizeBytes: item.fileSizeBytes,
                initialSpec: viewModel.sourcePCMSpec,
                onConfirm: { spec in viewModel.confirmRawPCMSpec(spec) },
                onCancel: { viewModel.cancelPendingRawPCM() }
            )
        }
        .alert(
            viewModel.alertTitle,
            isPresented: Binding(
                get: { viewModel.alertMessage != nil },
                set: { if !$0 { viewModel.alertMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(viewModel.alertMessage ?? "")
        }
        .alert(
            "试听提示",
            isPresented: Binding(
                get: { viewModel.playerService.playbackErrorMessage != nil },
                set: { if !$0 { viewModel.playerService.clearError() } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(viewModel.playerService.playbackErrorMessage ?? "")
        }
        .task {
            await viewModel.bootstrap()
        }
    }
}

// MARK: - Converter Workbench

private struct ConverterWorkbenchView: View {
    @ObservedObject var viewModel: AudioConverterViewModel
    @State private var isShowingFileImporter = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                importCard

                if viewModel.isLoadingSource {
                    loadingCard
                } else if let metadata = viewModel.sourceMetadata {
                    sourceMetadataCard(metadata)
                    targetSettingsCard
                    actionSection
                } else {
                    emptyWorkbenchHint
                }

                if let record = viewModel.latestRecord {
                    latestResultCard(record)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("AudioConverter")
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.audio, .movie, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let first = urls.first {
                    viewModel.handleIncomingFileURL(first)
                }
            case let .failure(error):
                viewModel.presentError(title: "选择文件失败", error: error)
            }
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard newItem != nil else { return }
            let picked = newItem
            selectedPhotoItem = nil
            viewModel.handleSelectedPhotoItem(picked)
        }
    }

    private var importCard: some View {
        HStack(spacing: 12) {
            Button {
                isShowingFileImporter = true
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title3)
                    Text("导入文件")
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.isConverting)

            PhotosPicker(
                selection: $selectedPhotoItem,
                matching: .videos,
                photoLibrary: .shared()
            ) {
                VStack(spacing: 6) {
                    Image(systemName: "video.badge.waveform")
                        .font(.title3)
                    Text("相册视频提音")
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isConverting)
        }
        .cardStyle()
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("正在解析媒体元数据...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .cardStyle()
    }

    private var emptyWorkbenchHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor.opacity(0.75))
            Text("选择音频、裸 PCM 或录屏视频")
                .font(.headline)
            Text("支持纯本地零依赖转码为 WAV / M4A (AAC) / CAF / PCM，也支持从其他 App 通过“分享”直接导入。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .cardStyle()
    }

    private func sourceMetadataCard(_ metadata: AudioMetadata) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: iconName(for: metadata.mediaKind))
                    .foregroundStyle(Color.accentColor)
                Text(metadata.fileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if metadata.mediaKind == .rawPCM {
                    Button("调整参数") {
                        viewModel.editCurrentRawPCMSpec()
                    }
                    .font(.caption.weight(.medium))
                    .disabled(viewModel.isConverting)
                }
            }

            Text(metadata.summaryLine)
                .font(.caption)
                .foregroundStyle(.secondary)

            if !viewModel.waveformSamples.isEmpty {
                WaveformPreviewView(samples: viewModel.waveformSamples)
                    .frame(height: 44)
            }

            if AudioPlayerService.isPlayableDirectly(url: metadata.fileURL, mediaKind: metadata.mediaKind) {
                MiniAudioPlayerBar(
                    url: metadata.fileURL,
                    title: "试听源文件",
                    playerService: viewModel.playerService
                )
            } else {
                Text(metadata.mediaKind == .rawPCM ? "裸 PCM 不支持直接试听，可转换后试听。" : "视频音轨将在转换后支持试听。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .cardStyle()
    }

    private var targetSettingsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("输出参数")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("快捷预设")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ConversionPreset.allCases) { preset in
                            let isSelected = viewModel.conversionSpec == preset.spec
                            Button {
                                viewModel.applyPreset(preset)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.title)
                                        .font(.caption.weight(.semibold))
                                    Text(preset.subtitle)
                                        .font(.caption2)
                                        .opacity(0.85)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .background(
                                    isSelected
                                        ? Color.accentColor
                                        : Color(.tertiarySystemGroupedBackground)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("输出格式")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("输出格式", selection: $viewModel.conversionSpec.outputFormat) {
                    ForEach(OutputAudioFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.segmented)
            }

            HStack {
                Text("采样率")
                    .font(.subheadline)
                Spacer()
                Picker("采样率", selection: $viewModel.conversionSpec.sampleRate) {
                    ForEach(AudioSampleRate.allCases) { rate in
                        Text(rate.displayName).tag(rate)
                    }
                }
                .pickerStyle(.menu)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("声道")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("声道", selection: $viewModel.conversionSpec.channels) {
                    ForEach(AudioChannelLayout.allCases) { layout in
                        Text(layout.displayName).tag(layout)
                    }
                }
                .pickerStyle(.segmented)
            }

            if viewModel.conversionSpec.outputFormat.supportsBitDepthSelection {
                VStack(alignment: .leading, spacing: 6) {
                    Text("位深")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("位深", selection: $viewModel.conversionSpec.bitDepth) {
                        ForEach(AudioBitDepth.allCases) { depth in
                            Text(depth.displayName).tag(depth)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            if viewModel.conversionSpec.outputFormat == .m4a {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("AAC 码率")
                            .font(.subheadline)
                        Spacer()
                        Picker("AAC 码率", selection: $viewModel.conversionSpec.aacBitRate) {
                            ForEach(AudioConverterViewModel.aacBitRatePresets, id: \.self) { rate in
                                Text("\(rate / 1000) kbps").tag(rate)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    if viewModel.conversionSpec.effectiveAACBitRate != viewModel.conversionSpec.aacBitRate {
                        Text("当前采样率与声道下实际编码码率将自动限制为 \(viewModel.conversionSpec.effectiveAACBitRate / 1000) kbps。")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if viewModel.conversionSpec.outputFormat == .pcm {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PCM 字节序")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("PCM 字节序", selection: $viewModel.conversionSpec.pcmByteOrder) {
                        ForEach(PCMByteOrder.allCases) { order in
                            Text(order.displayName).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("输出文件名（可选，不含扩展名）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("默认沿用源文件名", text: $viewModel.customOutputName)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        }
        .disabled(viewModel.isConverting)
        .cardStyle()
    }

    private var actionSection: some View {
        VStack(spacing: 10) {
            if viewModel.isConverting {
                let progress = viewModel.conversionProgress
                VStack(spacing: 8) {
                    ProgressView(value: progress?.fractionCompleted ?? 0, total: 1.0)
                    HStack {
                        Text(stageLabel(progress?.stage ?? .preparing))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(((progress?.fractionCompleted ?? 0) * 100).rounded()))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    Button(role: .cancel) {
                        viewModel.cancelConversion()
                    } label: {
                        Label("取消转换", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .cardStyle()
            } else {
                Button {
                    viewModel.startConversion()
                } label: {
                    Label("开始转换", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private func latestResultCard(_ record: ConversionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("转换完成", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Spacer()
                Text(record.spec.outputFormat.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text(record.outputFileName)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)

            if !record.spec.outputFormat.isRawPCM {
                MiniAudioPlayerBar(
                    url: record.outputURL,
                    title: "试听输出结果",
                    playerService: viewModel.playerService
                )
            } else {
                Text("裸 PCM 已导出至本地（无容器头，不支持直接试听）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                ShareLink(item: record.outputURL) {
                    Label("分享文件", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    viewModel.selectedTab = 1
                } label: {
                    Label("查看历史", systemImage: "clock")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .cardStyle()
    }

    private func iconName(for mediaKind: SourceMediaKind) -> String {
        switch mediaKind {
        case .audio: return "music.note"
        case .rawPCM: return "memorychip"
        case .video: return "film"
        }
    }

    private func stageLabel(_ stage: ConversionProgress.Stage) -> String {
        switch stage {
        case .preparing: return String(localized: "正在准备...")
        case .converting: return String(localized: "正在流式转码...")
        case .flushing: return String(localized: "正在排空缓冲 (EOF Flush)...")
        case .finalizing: return String(localized: "正在原子发布输出文件...")
        }
    }
}

// MARK: - Lightweight Supporting Views

private struct WaveformPreviewView: View {
    let samples: [Float]

    var body: some View {
        GeometryReader { proxy in
            let barCount = max(1, samples.count)
            let spacing: CGFloat = 2
            let totalSpacing = spacing * CGFloat(barCount - 1)
            let barWidth = max(1.5, (proxy.size.width - totalSpacing) / CGFloat(barCount))
            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(samples.enumerated()), id: \.offset) { _, value in
                    let height = max(3, proxy.size.height * CGFloat(min(max(value, 0.04), 1.0)))
                    RoundedRectangle(cornerRadius: barWidth / 2)
                        .fill(Color.accentColor.opacity(0.75))
                        .frame(width: barWidth, height: height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}

private struct MiniAudioPlayerBar: View {
    let url: URL
    let title: String
    @ObservedObject var playerService: AudioPlayerService

    private var isActive: Bool {
        playerService.currentlyPlayingURL == url
    }

    private var isPlayingThis: Bool {
        isActive && playerService.isPlaying
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    playerService.togglePlay(url: url)
                } label: {
                    Image(systemName: isPlayingThis ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(.medium))
                    if isActive && playerService.duration > 0 {
                        Slider(
                            value: Binding(
                                get: { playerService.currentTime },
                                set: { playerService.seek(to: $0) }
                            ),
                            in: 0...max(playerService.duration, 0.01)
                        )
                    }
                }

                if isActive {
                    Text("\(formattedTime(playerService.currentTime)) / \(formattedTime(playerService.duration))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func formattedTime(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let totalSeconds = Int(clamped.rounded())
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, secs)
    }
}

private extension View {
    func cardStyle() -> some View {
        self
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
