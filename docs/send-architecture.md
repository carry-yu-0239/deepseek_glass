# 发送与来源权限边界

基线为 `8dd45dd73fa1d24d6ce5d4ba49b677d1a9ba27b6`。从仓库根目录运行下面两条命令。第一条应当报告两个环并返回 1，第二条应当返回 0。

```sh
python3 tool/check_architecture.py 8dd45dd73fa1d24d6ce5d4ba49b677d1a9ba27b6
python3 tool/check_architecture.py
```

| 生产源码指标 | 基线 | 改造后 |
| --- | ---: | ---: |
| app.dart 行数 | 7449 | 6786 |
| app.dart 直接依赖的本地文件 | 82 | 78 |
| _send 行数，计至下一方法 | 347 | 236 |
| _generate 行数，计至下一方法 | 257 | 139 |
| lib 下 Dart 文件 | 113 | 120 |
| 本地 import、export 与 part 指令数 | 385 | 433 |
| 去重的 import/export 有向文件边 | 383 | 429 |
| Dart 文件级非平凡强连通分量 | 0 | 0 |
| lib 一级模块非平凡强连通分量 | 1 | 0 |
| Android 原生 Kotlin 文件非平凡强连通分量 | 1 | 0 |

指令总数保留同一文件的 import 和 export，包含原有的一条 part。去重的文件图按源和目标配对，排除 part 与 part of 的库成员关系。模块图按 lib 下第一段路径聚合，根文件独立，忽略模块内部边。Kotlin 以顶层类型声明和跨文件标识符引用近似检查，不能识别反射。脚本针对本仓库当前的源码语法，不替代编译。

新增的应用层文件各自显式导入所需的模型和服务，因此全库边数上升。页面仍持有输入控件、选中会话、路由和显示反馈。原先散落在页面中的状态现在按以下边界管理。

- `SessionDrafts` 按会话统一保存文本、附件、两类引用、更新时间及待恢复的文件 ID。保存仍构造原来的 `DraftSnapshot`。提交完成时逐项比较原稿，只有完全匹配才清理。课堂等待期间的比较沿用去除首尾空白的规则。
- `SendSubmission` 固定提交者和内容。`SendQueue` 持有撤销计时器、上传任务、客户端和中止信号。附件释放后等待历史写入完成，在导航微任务执行前复核权限并向原会话追加问题。
- `ClassroomSend` 在撤销窗口开始前记录提问时间和音频边界，控制补转等待及取消。课堂证据仍由 `ClassroomTurnPreparation` 选取。
- `ConversationSources` 持有知识缓存版本及循环解析保护，按当前资料计算引用和历史重放权限。`GenerationAttempt` 为单个问题准备检索和回复，沿用 `GenerationRuntime` 的待生成回复落盘顺序。落盘后用最新凭据、项目提示、工作区、课堂及消息来源重验请求证据。
- PDF 与界面共享 `lib/content` 的分段、流程图布局及 SVG，流式预览和绘制留在 UI。工作区文件名建议由唯一调用方所在的 storage 维护。消除了 services → ui 和 storage → services，其他方向保持。
- Android 启动命令携带调用 Activity 的实际类名，非导出的服务按会话保存它。进度与完成通知都显式指向本应用内该 Activity，沿用原 action、会话 ID、请求码和 PendingIntent 标志。MainActivity 继续处理冷启动和新 Intent。

## 验证

沿用仓库 CI 的 Flutter 3.50.1 和 fonttools 4.61.1。字体在本地构建时生成，不提交二进制。

```sh
flutter pub get
python3 tool/prepare_pdf_font.py
flutter analyze --no-fatal-infos
flutter test --concurrency=4
```

新增的 `test/send_boundaries_test.dart` 在不创建聊天页面的情况下验证草稿归属、拒绝提交、文件引用恢复、撤销窗口和保存期间撤销资料权限。最后一项通过真实生成运行时和模拟 HTTP 客户端断言没有网络请求。已有的 `background_upload_isolation_test.dart` 和 `generation_dispatch_characterization_test.dart` 从应用发送按钮进入，覆盖切换会话、停止、凭据撤销与保存失败。Prism 手势、课堂、PDF、通知入口等继续由原测试覆盖。

Android 另在临时目录按 CI 创建 runner 并应用 overlay，核对清单和源文件，使用 Kotlin 2.2.21、Android 35 与 Flutter embedding 及原生依赖编译全部 9 个 Kotlin 文件。未安装 APK 或连接实体设备。仍需在设备上验证后台进度和完成通知、点击后的冷启动与热启动、实际录音和玻璃效果。
