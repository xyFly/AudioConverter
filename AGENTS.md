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
├── Views/
│   ├── ContentView.swift            // 主工作台
│   ├── PCMSourceConfigSheet.swift   // 导入裸 PCM 时的源参数确认弹窗
│   └── HistoryListView.swift        // 转换历史列表与分享/删除
└── Resources/
    ├── Info.plist
    └── Assets.xcassets/
AudioConverterTests/
└── AudioModelsTests.swift
project.yml                          // XcodeGen 工程声明文件
AudioConverter.xcodeproj/            // 生成的 Xcode 工程
```

## 3. 线程模型与并发安全
- **UI 与播放器隔离：** SwiftUI 视图与轻量试听播放器 `AudioPlayerService` 严格运行在 `@MainActor`；主线程严禁执行磁盘 I/O 或音频编解码。
- **后台转码引擎：** 核心转码逻辑封装在 `actor AudioConversionService` 中，确保内部状态串行化与并发安全，所有跨隔离域数据模型须遵守 `Sendable`。
- **合作式取消：** 在流式分块读写与 Flush 循环中定期检查 `Task.checkCancellation()` / `Task.isCancelled`，保证取消请求可迅速响应并释放资源。
- **进度上报节流：** 进度回调按时间间隔（`AppConstants.progressThrottleInterval`）或最小进度步长（`AppConstants.progressMinDelta`）节流后再切回 `@MainActor` 更新 UI，避免高频刷新造成掉帧。

## 4. PCM / WAV 流式读写与内存限制
- **固定缓冲复用：** 严禁将整文件一次性读入内存；必须复用固定容量为 **4096 帧**（`AppConstants.streamBufferFrameCapacity`）的 `AVAudioPCMBuffer` 进行分块流式读写，确保长音频或录屏提音场景内存恒定。
- **EOF Flush：** 使用 `AVAudioConverter` 进行重采样、声道变换、位深转换或 AAC 编码时，源数据耗尽后必须返回 `.endOfStream` 并持续排空内部延迟缓冲，直到输出结束，防止尾部截断或丢帧。
- **裸 PCM 约束：** 导入裸 PCM 时须由用户显式确认源参数（`PCMSourceSpec`：采样率、声道、位深、字节序、交错方式）以构造 `AVAudioFormat`；导出裸 PCM 时仅写入原始采样字节流，不包含容器头。

## 5. 边界错误处理与原子文件输出
- **强类型错误模型：** 通过 `ConversionError: Error, LocalizedError, Equatable, Sendable` 显式覆盖文件缺失、权限拒绝、0 帧/空音频、缺少 PCM 源参数、视频无音轨、不支持的格式、参数配置非法、磁盘空间不足、转换器初始化失败、读写/编码失败、原子移动失败及用户取消等边界场景，并提供清晰的中文错误与恢复提示。
- **原子文件发布：** 所有输出先写入沙盒 `tmp/` 下的临时目录，配合 `defer` 确保异常或取消时自动清理临时文件；仅在全部帧写入、Flush 完成并关闭文件句柄后，才通过 `FileManager.moveItem` 原子移动至 `Documents/Exports/`。

## 6. 工程与协作规范
- **Plan-Before-Code：** 改动前先对齐设计与边界约束，按最小闭环分批生成与验证代码。
- **零第三方依赖：** 仅使用 Apple 系统框架（`Foundation`、`SwiftUI`、`AVFoundation`、`UniformTypeIdentifiers`）。
- **Swift 6 严格并发：** 工程启用 `SWIFT_VERSION = 6.0` 与 `SWIFT_STRICT_CONCURRENCY = complete`。
- **跨平台协作约束：**
  - Windows 主机：仅做代码编写与文档规划，**严禁手动修改 `.pbxproj`**。
  - macOS 主机：通过 XcodeGen（`project.yml`）或 Xcode 管理工程结构，负责模拟器编译验证、真机签名调试与 Archive 提审。
