# AudioConverter

纯本地、无广告、无内购的 iOS 音频格式与采样率转换工具，基于 **SwiftUI + Swift Concurrency + AVFoundation** 构建。

## 核心功能（v1.0）
- **格式与参数转换：** 支持常见音频（WAV / M4A / MP3 / CAF / AAC / FLAC）与裸 PCM 读入，输出为 `WAV` / `M4A (AAC)` / `CAF` / `PCM`；支持采样率（8kHz–48kHz）、声道（单声道/立体声）与位深（16-bit / 32-bit float）调整，以及 AAC 码率安全钳位与自定义输出文件名。
- **视频 / 录屏提取音频：** 支持在 App 内通过相册选择录屏/视频流式提取音轨，也支持从 **相册 App「共享」**（Share Extension + App Group）直接一键发送至 AudioConverter。
- **外部文件接收与试听：** 支持从 **文件 App** 及其他 App 通过“共享 / 用其他应用打开”直接导入（`CFBundleDocumentTypes`），内置元数据卡片、48 柱轻量波形预览与源/结果试听对比。
- **流式低内存处理：** 后台 `actor` 执行分块读写（4096 帧复用缓冲 + EOF Flush），支持随时取消、重名自动去重与原子文件输出。

## 开发与协作环境
- **技术栈：** SwiftUI / Swift Concurrency（Swift 6 严格并发）/ AVFoundation（零第三方依赖）
- **最低系统：** iOS 16.0
- **Bundle ID：** `io.github.xyfly.audioconverter`（Share Extension：`io.github.xyfly.audioconverter.share`）
- **App Group：** `group.io.github.xyfly.audioconverter`
- **编码与联调：**
  - Windows 主机：代码编写与文档规划（请勿手动修改 `.pbxproj`）
  - macOS（Xcode + XcodeGen）：工程生成、真机签名调试、Archive 打包与提审
- **协作规范：** 详见 [`AGENTS.md`](./AGENTS.md)

## 里程碑
- [x] 技术方案与工程规范确定
- [x] v1.0 核心模型与 `AudioConversionService` 流式引擎
- [x] SwiftUI 主工作台、PCM 配置弹窗、历史列表与相册 Share Extension
- [x] 真机单元测试（28/28 通过）与文件 App / 相册分享链路验证
- [ ] App Store Archive、TestFlight 与提交审核
