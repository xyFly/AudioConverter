import SwiftUI

struct PCMSourceConfigSheet: View {
    let fileName: String
    let fileSizeBytes: Int64
    let onConfirm: (PCMSourceSpec) -> Void
    let onCancel: () -> Void

    @State private var spec: PCMSourceSpec

    init(
        fileName: String,
        fileSizeBytes: Int64,
        initialSpec: PCMSourceSpec = PCMSourceSpec(),
        onConfirm: @escaping (PCMSourceSpec) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self._spec = State(initialValue: initialSpec)
    }

    private var estimatedFrames: Int64 {
        let bytesPerFrame = spec.bytesPerFrame
        guard bytesPerFrame > 0, fileSizeBytes > 0 else { return 0 }
        return fileSizeBytes / Int64(bytesPerFrame)
    }

    private var estimatedDuration: TimeInterval {
        guard spec.sampleRate.rawValue > 0 else { return 0 }
        return Double(estimatedFrames) / spec.sampleRate.rawValue
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("裸 PCM 源文件") {
                    LabeledContent("文件名") {
                        Text(fileName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.primary)
                    }
                    LabeledContent("文件大小", value: formattedBytes(fileSizeBytes))
                }

                Section {
                    Picker("采样率", selection: $spec.sampleRate) {
                        ForEach(AudioSampleRate.allCases) { rate in
                            Text(rate.displayName).tag(rate)
                        }
                    }

                    Picker("声道", selection: $spec.channels) {
                        ForEach(AudioChannelLayout.allCases) { layout in
                            Text(layout.displayName).tag(layout)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("位深", selection: $spec.bitDepth) {
                        ForEach(AudioBitDepth.allCases) { depth in
                            Text(depth.displayName).tag(depth)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("字节序", selection: $spec.byteOrder) {
                        ForEach(PCMByteOrder.allCases) { order in
                            Text(order.displayName).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("交错存储 (Interleaved)", isOn: $spec.isInterleaved)
                } header: {
                    Text("源音频参数")
                } footer: {
                    Text("裸 PCM 文件不包含容器头信息，请确保以上参数与原始录制或导出时的格式一致，否则声音速度、音调或噪声会异常。")
                }

                Section("参数预估") {
                    LabeledContent("每帧字节数", value: "\(spec.bytesPerFrame) B")
                    LabeledContent("预计总帧数", value: "\(estimatedFrames)")
                    LabeledContent("预计时长", value: formattedDuration(estimatedDuration))
                }
            }
            .navigationTitle("配置裸 PCM 参数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        onConfirm(spec)
                    }
                    .fontWeight(.semibold)
                    .disabled(estimatedFrames <= 0)
                }
            }
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        if clamped < 60 {
            return String(format: "%.2f 秒", clamped)
        }
        let totalSeconds = Int(clamped.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}
