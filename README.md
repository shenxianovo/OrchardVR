# quest-windows

把电脑上的窗口一个个搬进 Quest 3，戴着头显操作电脑：Quest 上是一个沉浸式工作空间，每个窗口一块面板，经 USB 有线传输。主要场景是同时开几个 Agent 对话（Claude Code、Codex、Antigravity、Chrome）写代码。

## 需求

| # | 需求 |
|---|---|
| 1 | 在 VR 里操作 Mac 和 Windows。手柄和手势射线能点，实体键盘能打字（含中文输入法） |
| 2 | 按窗口拆成独立面板 |
| 3 | 面板在空间里自由摆放，可以互相重叠 |
| 4 | 沉浸式：空间里只有工作窗口，没有系统窗口框；面板可调大小、远近、弯曲；背景可切换（摄像头透视、图片） |

不做：在 VRChat 等别的沉浸式应用里显示面板。要这个功能得走 SteamVR 叠加层 + ALVR，代价是整帧视频压缩让文字变糊。

## 架构

```
Mac（发送端）                              Quest 3（接收端）
  按应用采集窗口 ──画面──▶ USB（adb reverse）──▶ 每个窗口一块合成器层面板
  提窗口到前台、注入点击 ◀──输入── USB ◀── 射线点在哪块面板、哪个坐标
```

1. 点击：Quest 把「窗口 W 的 (x, y) 被点了」发给 Mac；Mac 把 W 提到最前，在对应屏幕坐标注入点击。
2. 键盘：实体键盘直接接 Mac。点击让 W 获得焦点后，打字和输入法都由 Mac 自己处理，Quest 不转发按键。

## 已定的参数

| 项 | 取值 | 依据 |
|---|---|---|
| 面板文字大小 | 相当于 2560×1600 屏上 VS Code 14 号字、250% 缩放；默认大小的面板约容纳 1024×640 逻辑像素，约 120 列 × 33 行 | 2026-12-07 在 Quest 3 默认面板里对比 150%–300% 五档，250% 起读着舒服 |
| Quest 端形态 | 沉浸式应用（Meta Spatial SDK 0.15.0），每个窗口一块合成器层面板 | 2026-12-08 先做了 Horizon 系统 2D 面板版，系统窗口框占地方、不能弯曲、背景不能换；沉浸式版实测文字清晰度、曲面、透视、点击和抓取都可以 |
| 面板物理尺寸 | 每个 Mac 点 1.4 mm，1.6 m 远（约每度 22 点） | 由上一行的 250% 缩放换算，2026-12-08 在沉浸式版实测可以 |
| 首个发送端 | Mac（Agent 都跑在 Mac 上） | Windows 之后作为第二个发送端经网络接入 |
| 首个输入方式 | 射线点击 | 实体鼠标在面板间移动（软件 KVM 式截获，或蓝牙鼠标直连 Quest）放到之后 |

## 待验证的风险

| 风险 | 验证方式 |
|---|---|
| 弹出菜单、右键菜单、输入法候选框是独立窗口，按窗口采集可能抓不到 | 首个原型的验收项：在面板里打开右键菜单、用中文输入法打字，看候选框是否出现 |
| Mac mini 没接显示器，唯一的屏幕是 OrchardScreen 会话建的虚拟屏；会话一断，窗口就没有屏幕可待 | 断开 OrchardScreen 后看窗口还能不能采集。不能的话，发送端自己建虚拟显示器（`CGVirtualDisplay`），或接 HDMI 假负载 |

## 运行 demo

Quest 用 USB 插 Mac，进入 Horizon 主界面后，在 Mac 上执行：

```sh
scripts/demo.sh
```

它会构建两端、安装 APK、建立 `adb reverse tcp:47380 tcp:47380`、在头显里打开 Quest Windows，然后在前台运行发送端（Ctrl-C 结束）。在列表里点窗口即开出对应面板。

| 目录 | 内容 |
|---|---|
| `mac/` | 发送端 `qw-sender`（Swift，ScreenCaptureKit），`--list` 列窗口，`--snapshot` 抓单帧；`Tools/check_sender.py` 是协议测试客户端 |
| `quest/` | Quest 沉浸式应用（Kotlin，Meta Spatial SDK）；面板、操作和参数见 `quest/README.md`；`tools/fake_sender.py` 是假发送端，联调步骤也在那里 |
| `docs/protocol.md` | 两端之间的协议 |

点击注入需要发送端所在的终端应用拥有「辅助功能」权限；没有权限时点击和滚动只会记日志，不生效。

## 开发环境

| 用途 | 工具 |
|---|---|
| Mac 发送端构建 | Xcode 27 / Swift 6 |
| Quest 应用构建 | JDK 27（brew `openjdk`）、Android 命令行 SDK（brew `android-commandlinetools`，已装 platform 37.2、build-tools 37.0.0）、Gradle Wrapper 9.9.3、AGP 9.5.3。Gradle 经 `~/.gradle/gradle.properties` 走本机代理 `127.0.0.1:17897` |
| 安装与调试 | adb（brew `android-platform-tools`），Quest 用 USB 插 Mac mini |
