# OrchardVR · Quest 3 接收端

进入沉浸式应用后，Mac 显示器自动排列在用户周围。控制面板列出名称、点尺寸、虚拟屏标记，点击一行可隐藏或重新显示。背景可切换为暗色或摄像头透视。用手柄侧键抓住面板可移动它，桌面输入由接在 Mac 上的实体键盘和鼠标处理。

| 项目 | 实现 |
|---|---|
| 布局 | 沿半径 1.6 m 的圆柱，在 1.15 m 高处按 Mac 横坐标相邻摆放，间隔 1°，整组居中 |
| 尺寸 | 弧长和高度分别按点宽、点高乘 1.4 mm。Surface 使用显示器原生像素 |
| 显示 | Meta Spatial SDK 0.15.0 的 VideoSurfacePanelRegistration、圆柱曲面和 HIGHEST_QUALITY 合成器层滤波 |
| 解码 | 每块可见显示器一个低延迟 HEVC MediaCodec，优先 Qualcomm 低延迟解码器；收到输出立即渲染到面板 Surface |
| 连接 | 一条列表连接，每块可见显示器一条视频连接；隐藏面板会释放连接和解码器 |

## 构建与运行

先在 Mac 上运行 `scripts/build-mac-app.sh` 并打开 `~/Applications/OrchardVR.app`。首次启动授予 OrchardVR 屏幕录制权限。USB 连接 Quest 并允许调试，Mac 应用会自动设置转发。进入 Horizon 主界面后，在 `quest/` 目录安装并打开 OrchardVR：

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
./gradlew assembleDebug
adb install -r build/outputs/apk/debug/quest-debug.apk
adb shell am start -n dev.orchardvr/.WorkspaceActivity
adb logcat -s OrchardVR:I
```

OrchardVR 日志记录解码器名称、输入配置及输出格式。每 5 秒按显示器统计接收帧数、字节数、输出帧数、送入解码器到输出可用的平均和最大毫秒数、IDR 数、关键帧请求数和错误数。曲面摆放、文字清晰度、黑位和光标跟手感需要戴头显确认。[协议 v2](../docs/protocol.md)
