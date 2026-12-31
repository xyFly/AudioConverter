# AudioConverter

纯本地、无广告、无内购的 iOS 音频格式与采样率转换工具，基于 **SwiftUI + AVFoundation** 构建。

## 核心功能（v1.0）
- **格式与参数转换：** 支持常见音频（WAV / M4A / MP3 / CAF / AAC / FLAC）与裸 PCM 读入，输出为 `WAV` / `M4A (AAC)` / `CAF` / `PCM`；支持采样率（8kHz–48kHz）、声道（单声道/立体声）与位深（16-bit / 32-bit float）调整。
- **视频 / 录屏提取音频：** 支持从系统相册直接选择录屏或视频，流式提取音轨。
- **外部文件接收与试听：** 支持从其他 App 通过“分享 / 用其他应用打开”直接导入，内置元数据卡片与轻量试听对比。
- **流式低内存处理：** 后台 `actor` 执行分块读写（4096 帧复用缓冲），支持随时取消与原子文件输出。

## 开发与协作环境
- **技术栈：** SwiftUI / Swift Concurrency / AVFoundation（零第三方依赖）
- **编码与联调：**
  - Windows 主机（Antigravity）：代码编写与文档规划（请勿手动修改 `.pbxproj`）
  - macOS（Xcode）：真机签名调试、Archive 打包与提审
- **协作规范：** 详见 [`AGENTS.md`](./AGENTS.md)

## 里程碑
- [x] 技术方案与工程规范确定
- [ ] v1.0 核心模型与 `AudioConversionService` 流式引擎
- [ ] SwiftUI 主工作台、PCM 配置弹窗与历史列表
- [ ] 真机回归测试与 App Store 提交审核