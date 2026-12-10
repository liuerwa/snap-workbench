/*
# 录屏与本地视频裁剪

集成 API（均在 MainActor）：

```swift
// 初始化即打开并自行持有窗口；不会自动开始采集。
_ = RecordingWindowController()

// applicationShouldTerminate 返回 .terminateLater 后调用。
// 等全部录制停止、保存及资源释放完成，再 reply(toApplicationShouldTerminate: true)。
await RecordingWindowController.prepareForTermination()
```

`prepareForTermination()` 会启动所有窗口的关闭流程并等待完成，之后清空控制器持有表。
窗口关闭、重复退出请求及退出时再次关闭窗口，共用幂等关闭状态：每个完成回调均恰好执行一次。
退出准备开始后不再打开新的录制窗口；该 API 用于已决定退出的流程。

实现文件：

- `RecordingWindowController.swift`：中文 SwiftUI/AppKit 窗口、状态、计时、保存面板、裁剪预览、退出集成。
- `RecordingSession.swift`：权限、目标检查、SCK 配置、开始/停止、文件提交及清理。
- `RecordingWriter.swift`：串行队列上的 H.264/AAC AVAssetWriter、SCK 采样、AVCaptureSession 麦克风及主机时钟转换。
- `RecordingRegionPicker.swift`：单屏拖拽框选，支持 Esc、取消及屏幕移除。
- `RecordingVideoFiles.swift`：本地异步导出、双音轨混音、解码校验、目标目录内临时文件及完成后替换。
- `RecordingModels.swift`：裁剪时间、区域坐标、分辨率、采样时间轴及关闭回调汇合。

行为与边界：

- macOS 14 起可用；录制使用 ScreenCaptureKit + AVAssetWriter，不依赖 SCRecordingOutput 或 macOS 15 麦克风捕获。
- 支持屏幕、其他应用窗口及单屏区域；屏幕/区域通过 application filter 排除本进程，窗口模式仅允许选其他进程的窗口。系统音频也排除本进程。
- 15/24/30/60 FPS，三个质量档的最长边上限为 1280/1920/3840 像素（不放大源画面），保留纵横比并对齐 H.264 偶数尺寸；实际帧率受系统调度及编码背压影响。
- 系统音频与麦克风均默认关闭；两者同时开启时，停止后异步重编码混为一条音轨，以保证普通播放器可同时听到。
- 麦克风默认设备通过 AVCaptureSession 采集；`synchronizationClock` 转为 SCK 主机时钟。输入切断/采集中断会停止并报错。
- 打包应用需要 `NSMicrophoneUsageDescription`；缺失时提前报中文错误，不触发可能终止进程的权限请求。权限拒绝不会静默降级为无声录制。沙盒集成需自行配置音频输入与用户所选文件访问权限；本模块不改 plist 或签名。
- 每次录制都需主动开始并选择保存位置；录制为 H.264/AAC MOV。关闭窗口及正常退出时停止并保存；准备阶段取消则清理并丢弃。
- 无有效首帧、编码失败、停止失败或保存失败均报错。停止后的临时视频需有视频轨道、正时长并成功解码一帧才可发布。静态屏幕会补末帧保留录制时长。
- 裁剪支持本地可解码视频，预览及起止滑块/文本，异步导出 MOV/MP4；重新编码以支持非关键帧时间点，精度受源视频帧间隔影响。不支持覆盖原视频（包括符号链接及硬链接别名）。
- 临时文件位于目标目录；失败/取消会删除临时文件。已存在目标仅在生成并验证成功后替换。进程被强杀或系统断电不属于正常关闭保证范围。
- 关闭期间若保存失败会显示错误提示；关闭回调在用户确认错误和资源清理后完成。

测试采用 Swift Testing：
- `Tests/SnapWorkbenchTests/RecordingTests.swift` 覆盖多屏坐标、裁剪约束、时间解析、H.264 尺寸、音频默认关闭、独立音轨单调时间戳、文件替换/丢弃及并发/重入关闭回调。
- `Tests/SnapWorkbenchTests/RecordingIntegrationTests.swift` 使用 AVAssetWriter/CVPixelBuffer 生成 3 秒 H.264 视频，不请求任何采集权限；实际调用 validate/trim/export 验证 MOV/MP4 轨道、时长和对应源时间的解码帧。
- 离线集成另覆盖空/截断视频拒绝、正在导出时的任务取消及显式取消、目标保留/不发布与临时文件清理；合成 440/880 Hz 双音轨，混音导出后解码 AAC/PCM 并检查两种频率均存在。
- 运行 `./scripts/swift.sh test --filter Recording`：2026-12-10 通过 15 个测试（6 个 suite，参数化测试另计 case）；离线媒体集成 4 个测试、6 个 case 均通过。
`RecordingStandaloneRunner.swift` 仅在 `RECORDING_STANDALONE_TEST_RUNNER` 定义时提供入口，供缺少 XCTest 的 CLT 单独运行本模块测试；正常 SwiftPM 测试不增加入口。
可选保留本地 UI 验证样本（目录已被仓库 .gitignore 排除）：
`RECORDING_QA_FIXTURE_DIRECTORY="$PWD/.build-cache/qa-fixtures" ./scripts/swift.sh test --filter Recording`
会保留 3 秒无声源视频、1.5 秒裁剪 MOV/MP4，以及包含 440/880 Hz 双音源混音的 3 秒 MOV；普通测试运行仍清理所有临时文件。
实机授权、实际捕获音画及系统播放器的 UI 验收由集成方执行。

*/
