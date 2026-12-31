import SwiftUI

struct HistoryListView: View {
    let records: [ConversionRecord]
    let totalSizeBytes: Int64
    @ObservedObject var playerService: AudioPlayerService
    let onDelete: (ConversionRecord) -> Void
    let onClearAll: () -> Void
    let onRefresh: () async -> Void

    @State private var isConfirmingClearAll = false

    var body: some View {
        Group {
            if records.isEmpty {
                emptyStateView
            } else {
                listView
            }
        }
        .navigationTitle("转换历史")
        .toolbar {
            if !records.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        isConfirmingClearAll = true
                    }
                }
            }
        }
        .alert("清空所有历史与导出文件？", isPresented: $isConfirmingClearAll) {
            Button("取消", role: .cancel) {}
            Button("清空全部", role: .destructive, action: onClearAll)
        } message: {
            Text("这将删除 Documents/Exports/ 中的所有导出音频文件及历史记录，且无法恢复。")
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 46))
                .foregroundStyle(.secondary)
            Text("暂无转换记录")
                .font(.headline)
            Text("转换完成的音频文件会自动保存在本地，并可随时试听或分享。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private var listView: some View {
        List {
            Section {
                HStack {
                    LabeledContent("共 \(records.count) 个文件") {
                        Text(formattedBytes(totalSizeBytes))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("导出记录") {
                ForEach(records) { record in
                    HistoryRecordRow(
                        record: record,
                        playerService: playerService
                    )
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            onDelete(record)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await onRefresh()
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

private struct HistoryRecordRow: View {
    let record: ConversionRecord
    @ObservedObject var playerService: AudioPlayerService

    private var isActive: Bool {
        playerService.currentlyPlayingURL == record.outputURL
    }

    private var isPlayingThis: Bool {
        isActive && playerService.isPlaying
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(record.outputFileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(record.spec.outputFormat.displayName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }

            Text(metadataSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if isActive {
                VStack(spacing: 4) {
                    ProgressView(
                        value: min(max(playerService.currentTime, 0), max(playerService.duration, 0.001)),
                        total: max(playerService.duration, 0.001)
                    )
                    HStack {
                        Text(formattedDuration(playerService.currentTime))
                        Spacer()
                        Text(formattedDuration(playerService.duration))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                if !record.spec.outputFormat.isRawPCM {
                    Button {
                        playerService.togglePlay(url: record.outputURL)
                    } label: {
                        Label(
                            isPlayingThis ? "暂停" : "试听",
                            systemImage: isPlayingThis ? "pause.fill" : "play.fill"
                        )
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Text("裸 PCM 不支持直接试听")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                ShareLink(item: record.outputURL) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    private var metadataSummary: String {
        var parts: [String] = [
            record.spec.sampleRate.displayName,
            record.spec.channels.displayName
        ]
        if record.spec.outputFormat == .m4a {
            parts.append("\(record.spec.effectiveAACBitRate / 1000) kbps")
        } else {
            parts.append(record.spec.bitDepth.displayName)
        }
        parts.append(formattedDuration(record.durationSeconds))
        parts.append(formattedBytes(record.outputFileSizeBytes))

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MM-dd HH:mm"
        parts.append(dateFormatter.string(from: record.createdAt))
        return parts.joined(separator: " · ")
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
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
