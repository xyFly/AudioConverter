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

    /// App Group 标识符（主 App 与 Share Extension 共享导入文件）
    static let appGroupIdentifier = "group.io.github.xyfly.audioconverter"

    /// App Group 共享导入子目录名
    static let sharedImportsDirectoryName = "SharedImports"

    /// 主 App 自定义 URL Scheme（用于 Share Extension 唤醒导入）
    static let urlScheme = "audioconverter"

    /// 上次输出参数持久化 Key（UserDefaults）
    static let lastConversionSpecDefaultsKey = "io.github.xyfly.audioconverter.lastConversionSpec"
}
