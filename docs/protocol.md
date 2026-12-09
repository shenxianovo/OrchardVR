# OrchardVR 显示器视频协议 v2

OrchardVR 菜单栏应用监听 `127.0.0.1:47380`。Mac 应用检测到已授权的 USB 设备后会检查并补齐端口映射。Quest 通过 `adb reverse tcp:47380 tcp:47380` 连接同一回环地址。控制面板用一条列表连接，每块打开的视频面板另用一条连接。每条连接同时最多订阅一块显示器。

每条消息为 `u32 length | u8 type | payload`。length 是 type 和 payload 的字节数。整数为大端序，JSON 为 UTF-8。

## Mac → Quest

| type | 名称 | payload |
|---|---|---|
| `0x01` | HELLO | JSON `{"version":2}` |
| `0x02` | DISPLAYS | JSON 数组，按 x 升序。连接时紧随 HELLO 发送，显示器增删、尺寸、排列等字段变化时重发完整列表 |
| `0x03` | VIDEO_FORMAT | `u32 displayId, u16 pixelWidth, u16 pixelHeight`，后接 Annex-B 格式的 VPS、SPS、PPS |
| `0x04` | VIDEO_FRAME | `u32 displayId, u32 seq, u64 captureMicros, u8 flags`，后接一个 Annex-B HEVC 访问单元。flags 的 bit 0 表示 IDR |
| `0x05` | DISPLAY_GONE | `u32 displayId`，表示订阅的显示器已消失、采集或编码失败，或订阅时已不存在。Mac 随即取消该订阅；Quest 断开这条视频连接，重连后重新订阅 |

DISPLAYS 元素示例：

```json
{"id":49,"name":"OrchardVR 1","x":1920,"y":0,"width":1920,"height":1200,"scale":2,"pixelWidth":3840,"pixelHeight":2400,"virtual":true,"main":false}
```

id 为原始 CGDirectDisplayID。x、y、width、height 以点为单位，原点为 Quartz 全局坐标左上。scale 为 backing scale，pixelWidth、pixelHeight 为视频原生像素。virtual 表示本发送端进程创建的虚拟屏，main 表示 macOS 主显示器。seq 按显示器递增，在 u32 边界回绕。captureMicros 使用 Mac 的单调时钟，以微秒表示原始采集时间；重复编码同一画面时可相同。

## Quest → Mac

| type | 名称 | payload |
|---|---|---|
| `0x10` | SUBSCRIBE | `u32 displayId`，建立或更换订阅 |
| `0x11` | REQUEST_KEYFRAME | `u32 displayId`，请求当前订阅的下一个 IDR |

每次订阅和尺寸变化后，先发送 VIDEO_FORMAT，再发送 IDR。正在采集的显示器可立即用最近一次完整采集的像素编码 IDR；首次启动采集时使用第一张完整画面。解码器重建、出错或缺少参考帧时，接收端请求 IDR 并丢弃此前无法解码的 P 帧。

## 背压

每条连接最多保留三帧待发送视频，含正在发送的一帧。超过上限会丢弃该连接尚未开始发送的视频及导致溢出的帧。已开始的消息发完后，先发控制消息，队列排空就用最新采集画面请求 IDR，再从 IDR 恢复该连接。控制消息按序优先发送，其他订阅者可继续使用同一编码器。
