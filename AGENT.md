# AGENTS.md — AudioConverter (iOS v1.0)

## 1. 项目概览
- **定位：** 纯本地、零依赖、无内购的 iOS 音频格式与采样率转换工具（支持 PCM/WAV 互转、常见音频解码转码、系统录屏/视频提取音轨、外部 App 分享打开与试听）。
- **技术栈：** SwiftUI + Swift Concurrency (`async/await` / `actor` / `@MainActor`) + `AVFoundation`。
- **首版边界（Anti-Scope）：**
  - 不引入 FFmpeg / LAME 等第三方重型 C 库（v1.0 输出格式限定为 `WAV` / `M4A (AAC)` / `CAF` / `PCM`）。
  - 不做账号系统、云同步、后台视频转码（MOV→MP4）或复杂波形缩放控件。

## 2. 目录结构约定
```text
AudioConverter/
├── App/
│   ├── AudioConverterApp.swift      // 入口、onOpenURL 接收外部文件
│   └── AppConstants.swift           // 缓冲区大小、预设常量、沙盒路径
├── Models/
│   ├── AudioFormatSpec.swift        // 源/目标格式契约（格式、采样率、声道、位深）
│   ├── AudioMetadata.swift          // 元数据（时长、大小、源格式、采样率）
│   └── ConversionError.swift        // 强类型错误枚举与 LocalizedError 文案
├── Services/
│   ├── AudioConversionService.swift // actor：核心转码引擎（流式读写、取消控制）
│   ├── AudioMetadataService.swift   // 异步解析元数据与波形抽样
│   ├── AudioPlayerService.swift     // @MainActor：试听播放器（AVAudioPlayer）
│   └── FileStorageService.swift     // 沙盒 Documents/Exports 管理与清理
└── Views/
    ├── ContentView.swift            // 主工作台
    ├── PCMSourceConfigSheet.swift   // 导入裸 PCM 时的源参数确认弹窗
    └── HistoryListView.swift        // 转换历史列表与分享/删除