# OrchardVR

在 Quest 3 里把 Mac 的每块显示器放在一块可抓取的曲面面板上。实体键盘和鼠标接在 Mac 上。鼠标跨屏、输入法候选框、菜单和光标都随桌面一起显示。

## 视频链路

```text
Mac mini                                       USB                  Quest 3
系统显示器 ─┐
           ├─ ScreenCaptureKit → VideoToolbox ── adb reverse ──→ MediaCodec → 面板 Surface → 合成器
虚拟显示器 ─┘       每块已订阅的显示器一条 HEVC 流                     每块可见显示器一个解码器
```

列表连接跟踪 macOS 的显示器排列。新显示器自动开面板，控制面板可以隐藏、重新显示和切换透视。视频采用原生像素、HEVC Main 8-bit 4:2:0、BT.709 全范围，目标 40 Mbit/s，采集上限 60 fps。每块面板每个 Mac 点占 1.4 mm，在半径 1.6 m 的圆柱上按桌面横坐标从左向右排列。

## 运行

1. 在仓库根目录运行 `scripts/build-mac-app.sh`，然后用 `open ~/Applications/OrchardVR.app` 启动菜单栏应用。脚本用本机的 `Orisumi Development` 身份签名。
2. 首次启动时，在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许 OrchardVR 录屏。如果系统要求重新打开应用，按提示操作。
3. 用 USB 接上 Quest 3，在头显上允许 USB 调试并进入 Horizon 主界面。Mac 应用每 3 秒检查 adb 和端口映射，缺少映射时自动建立。
4. 首次使用先安装 Quest 应用，之后直接在头显中打开 OrchardVR。两端一并构建、安装并打开可运行 `scripts/demo.sh`。[Quest 安装步骤](quest/README.md)

菜单显示 Quest 的连接状态和每块已订阅显示器的编码帧率。默认创建两块 1920×1200 点的 2× HiDPI 虚拟屏，可选 0–3 块，数量与各屏分辨率会保存。修改分辨率会在原屏上切换，减少数量从末尾移除。断开 Quest 后虚拟屏继续保留，退出 Mac 应用才会释放。屏幕共享高性能会话在线时只能有一块虚拟屏在线，见已知问题。菜单中可以开启登录时启动。

macOS 有时会在虚拟屏释放后保留其离线身份，占住同一厂商、产品和序列号。OrchardVR 优先复用原序列号以保留排列。创建返回空值时，应用递增保存的 generation，以 `generation × 16 + 屏号` 重新分配序列号，最多重试 5 次。看到菜单的身份更换提示后，可在「系统设置 → 显示器」重新排列受影响的屏幕。

| 观察项 | 命令 |
|---|---|
| 显示器 ID 与布局 | `python3 mac/Tools/check_sender.py` |
| 订阅与录制 | `python3 mac/Tools/check_sender.py --display ID --seconds 10 --save desktop.h265` |
| Mac 日志 | `log stream --predicate 'subsystem == "dev.orchardvr.mac"'` |
| Quest 解码统计 | `adb logcat -s OrchardVR:I` |

## 验证重点

| 风险 | 观察方式 |
|---|---|
| 多块高分屏同时使用硬件编解码器，资源及延迟随场景变化 | 对照每块屏的编码耗时、背压丢帧、解码耗时和输出数 |
| 4:2:0 色度抽样影响彩色小字，光标延迟影响指向 | 戴头显查看编辑器内的彩色文字，移动实体鼠标跨屏 |
| 虚拟显示器依赖私有 CoreGraphics 接口 | 升级 macOS 后检查两块虚拟屏的创建、HiDPI 尺寸和退出时移除 |

## 已知问题

2026-12-08 在本机（macOS 27.2，Mac mini M6）实测：

| 问题 | 现象 | 状态 |
|---|---|---|
| 屏幕共享会话期间只能有一块虚拟屏在线 | 原因在 macOS：屏幕共享高性能会话（如 OrchardScreen）在线时，系统会建自己的虚拟屏，此时只容得下我们一块，后建或后设置的那块在线、其余下线；会话连上时我们的屏全部下线。没有会话时三块都能同时在线 | 全部下线时应用重新设置第一块；会话断开后 macOS 自动恢复其余的屏。需要多块屏时不要连屏幕共享 |
| 虚拟屏身份被占住 | 某个厂商/产品/序列号建过一次，进程退出后仍作为离线显示器保留，同身份再建返回 nil | 应用用 `generation × 16 + 序号` 作序列号，失败时 generation 递增；代价是 macOS 记不住排列。重启能否清除未验证 |
| 文字发虚 | 戴头显看文字不够清楚 | 原因未分：4:2:0 色度、低延迟码率控制下静止帧的量化、视频面板缩小时无 mipmap（约每度 40 像素铺到头显约每度 25 像素）三者都可能 |
| 编码偏慢 | 平均每帧 17–24 ms，最大约 32 ms | 未处理。宽或高不是 16 倍数的屏（如 OrchardScreen 3412×2132）原先走 VideoToolbox 自行补齐的慢路径，达 80–140 ms；现先用 GPU 复制到编码器带填充的缓冲区，约 3 ms |
| 鼠标不跟手 | 戴头显移动鼠标，光标平滑但整体滞后（用户通过 OrchardScreen 用 Windows 键鼠操作） | 剩余延迟在屏幕共享的输入链路：Windows 屏幕共享画面里的 Mac 光标同样滞后，而 Windows 本地光标跟手；Mac 端约 45 Hz 平稳收到光标更新，经 Tailnet ping 约 10 ms。OrchardVR 一侧为编码约 23 ms、Quest 解码约 8 ms。可改为键鼠直连 Mac 或用只传输入的软件键鼠共享 |
| 视频面板拖不动 | 手柄侧键抓不住显示器面板（控制面板能抓） | 已给曲面屏加 `IsdkCurvedPanel`，平面、曲面能否抓取待实测 |

Mac 使用 Swift 6 和 ScreenCaptureKit。Quest 使用 Meta Spatial SDK 0.15.0、Homebrew JDK、Android SDK 37.2 和 Gradle Wrapper。两端协议及头显操作分别见 [协议 v2](docs/protocol.md) 和 [Quest 接收端](quest/README.md)。
