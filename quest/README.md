# Quest 3 接收端

沉浸式应用（Meta Spatial SDK 0.15.0）。打开后整个空间只有工作窗口：前下方是窗口列表面板，点一行在周围弧线上开出该窗口的面板，再点一次关闭（已开的行前有 ●）。

| 操作 | 效果 |
|---|---|
| 扳机 / 捏合短按 | 左键点击；移动超过系统触摸阈值后变为拖动 |
| 原地长按 500 ms | 右键 |
| 手柄侧键抓住面板 | 移动面板，移动时面板保持朝向自己 |
| 列表「新面板：平面/曲面」 | 之后新开的面板用平面还是曲面（曲面半径 1.6 m） |
| 列表「背景：暗/透视」 | 切换纯黑背景和摄像头透视 |

## 面板

| 项 | 取值 | 说明 |
|---|---|---|
| 渲染 | 合成器层，`LayerFilters.HIGHEST_QUALITY` | 窗口画面不进应用的眼缓冲，由系统合成器直接采样一次，文字不经两次缩放 |
| 贴图分辨率 | Mac 窗口原生像素（点 × scale），长边上限 4096 | `DpDisplayOptions` 用 160 dpi，1 dp = 1 贴图像素 |
| 物理尺寸 | 每个 Mac 点 1.4 mm，放在 1.6 m 远、视线高 1.15 m | 约每度 22 个 Mac 点，对应 2D 面板时期测得的 250% 缩放 |
| 摆放 | 依次放在 0°、±38°、±76° | |

每块面板独占一条 TCP 连接，先读 HELLO、WINDOWS 再订阅。接收线程把 PNG 交给后台解码器；正在解码时新到的 PNG 替换上一张待解码图。触摸坐标按画面区域归一化，左上角为 (0, 0)。[协议 v1](../docs/protocol.md)

## 构建与安装

在 `quest/` 目录执行。Gradle 9.9.3、AGP 9.5.3 内置 Kotlin、Android SDK 37.2、Build Tools 37.0.0，minSdk 和 targetSdk 为 34。

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
./gradlew assembleDebug
adb install -r build/outputs/apk/debug/quest-debug.apk
adb reverse tcp:47380 tcp:47380
adb shell am start -n dev.questwindows/.WorkspaceActivity
adb logcat -s QW:I
```

日志每 5 秒打印每块面板的接收帧数、平均 PNG 字节数、平均解码毫秒和被替换的待解码帧数。沉浸式应用运行时 `adb exec-out screencap` 拿不到画面，要戴头显看。

## 用假发送端联调

`tools/fake_sender.py` 默认监听 Mac 回环地址 47381，提供窗口 101（800 × 500 点）和 202（400 × 600 点），计数图每秒更新 5 次，并打印收到的订阅、点击、拖动和滚动。

```sh
python3 -I tools/fake_sender.py
adb reverse tcp:47380 tcp:47381
adb shell am start -n dev.questwindows/.WorkspaceActivity
```

测完按 Ctrl-C，再把映射改回真实发送端：`adb reverse tcp:47380 tcp:47380`。
