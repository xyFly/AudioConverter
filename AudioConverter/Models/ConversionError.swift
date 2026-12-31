import Foundation

enum ConversionError: Error, LocalizedError, Equatable, Sendable {
    case fileNotFound(fileName: String)
    case fileAccessDenied(fileName: String)
    case emptyAudioFile(fileName: String)
    case missingPCMSourceSpec
    case noAudioTrackFound(fileName: String)
    case unsupportedFormat(detail: String)
    case invalidFormatConfiguration(detail: String)
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case converterInitializationFailed(detail: String)
    case readFailed(detail: String)
    case writeFailed(detail: String)
    case conversionFailed(detail: String)
    case outputMoveFailed(detail: String)
    case cancelled

    var isCancellation: Bool {
        self == .cancelled
    }

    var errorDescription: String? {
        switch self {
        case let .fileNotFound(fileName):
            return "找不到源文件：“\(fileName)”。"
        case let .fileAccessDenied(fileName):
            return "无法访问源文件：“\(fileName)”，权限被拒绝。"
        case let .emptyAudioFile(fileName):
            return "源文件“\(fileName)”不包含有效音频帧（0 帧或文件为空）。"
        case .missingPCMSourceSpec:
            return "导入裸 PCM 文件时缺少源参数配置。"
        case let .noAudioTrackFound(fileName):
            return "文件“\(fileName)”中未检测到可用的音轨。"
        case let .unsupportedFormat(detail):
            return "不支持的音频格式：\(detail)"
        case let .invalidFormatConfiguration(detail):
            return "音频格式参数配置无效：\(detail)"
        case let .insufficientDiskSpace(requiredBytes, availableBytes):
            let formatter = ByteCountFormatter()
            formatter.allowedUnits = [.useAll]
            formatter.countStyle = .file
            let requiredText = formatter.string(fromByteCount: requiredBytes)
            let availableText = formatter.string(fromByteCount: availableBytes)
            return "磁盘空间不足：预计需要 \(requiredText)，当前可用 \(availableText)。"
        case let .converterInitializationFailed(detail):
            return "无法初始化音频转换器：\(detail)"
        case let .readFailed(detail):
            return "读取音频数据失败：\(detail)"
        case let .writeFailed(detail):
            return "写入输出文件失败：\(detail)"
        case let .conversionFailed(detail):
            return "音频转码过程中出错：\(detail)"
        case let .outputMoveFailed(detail):
            return "输出文件保存失败：\(detail)"
        case .cancelled:
            return "转换任务已取消。"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .fileNotFound:
            return "请确认文件未被移动或删除后重新选择。"
        case .fileAccessDenied:
            return "请通过“文件”或系统分享菜单重新授权导入该文件。"
        case .emptyAudioFile:
            return "请选择包含有效音频内容的非空文件。"
        case .missingPCMSourceSpec:
            return "请先指定裸 PCM 的采样率、声道数、位深和字节序。"
        case .noAudioTrackFound:
            return "请选择包含音频轨道的视频或音频文件。"
        case .unsupportedFormat:
            return "请尝试将源转换为 WAV、M4A、CAF 或 PCM 等常见格式。"
        case .invalidFormatConfiguration:
            return "请检查目标采样率、声道、位深与编码码率设置。"
        case .insufficientDiskSpace:
            return "请清理设备存储空间或历史导出文件后重试。"
        case .converterInitializationFailed, .conversionFailed:
            return "请尝试调整目标采样率、位深或输出格式后重试。"
        case .readFailed:
            return "请确认源文件未损坏且格式匹配。"
        case .writeFailed, .outputMoveFailed:
            return "请确认设备仍有足够可用空间后重试。"
        case .cancelled:
            return "如需转换，请重新开始任务。"
        }
    }
}
