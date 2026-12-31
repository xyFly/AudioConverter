import AVFoundation
import Foundation

enum AppConstants {
    /// 流式读写复用的固定帧缓冲区大小
    static let streamBufferFrameCapacity: AVAudioFrameCount = 4096

    /// 进度回调最小时间间隔（秒）
    static let progressThrottleInterval: TimeInterval = 0.05

    /// 进度回调最小变化阈值
    static let progressMinDelta: Double = 0.01

    /// 导出文件目录名（位于 Documents 下）
    static let exportsDirectoryName = "Exports"

    /// 转码临时目录名（位于 tmp 下）
    static let tempDirectoryName = "AudioConverterTemp"

    /// 默认 AAC 编码码率（bps）
    static let defaultAACBitRate: Int = 192_000

    /// 最小可用磁盘空间安全余量（字节）
    static let minimumFreeSpaceMarginBytes: Int64 = 10 * 1024 * 1024
}
