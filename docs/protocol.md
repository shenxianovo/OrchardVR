# 传输协议 v1

Mac 发送端在 `127.0.0.1:47380` 监听 TCP。Quest 应用连 `127.0.0.1:47380`，经 `adb reverse tcp:47380 tcp:47380` 走 USB 到达 Mac。

每块面板、以及窗口列表页，各自用一条连接。一条连接最多订阅一个窗口。

## 消息格式

```
u32 length   // 之后 type + payload 的字节数
u8  type
payload
```

整数和浮点数一律大端序（network byte order）。JSON 为 UTF-8。

## 发送端 → Quest

| type | 名称 | payload |
|---|---|---|
| `0x01` | HELLO | JSON `{"version":1}`，连接建立后立即发送 |
| `0x02` | WINDOWS | JSON 数组，见下。连接建立后紧随 HELLO 发送一次；之后窗口出现、消失、改名或改尺寸时再发完整列表 |
| `0x03` | FRAME | `u32 windowId, u32 seq, u16 pixelWidth, u16 pixelHeight`，后接完整 PNG |
| `0x04` | CLOSED | `u32 windowId`：订阅的窗口已关闭 |

WINDOWS 的元素：

```json
{"id": 1234, "app": "Terminal", "bundleId": "com.apple.Terminal",
 "title": "quest-windows — claude", "width": 1000, "height": 700, "scale": 2.0}
```

`id` 是 macOS 的 `CGWindowID`；`width`、`height` 是窗口的点（point）尺寸；`scale` 是窗口所在屏幕的 backing scale。

FRAME 只发给订阅了该窗口的连接，且只在窗口内容变化时发。`seq` 每个窗口单调递增。连接来不及接收时，发送端丢弃中间帧，只保留每个窗口的最新一帧，不排队积压。

## Quest → 发送端

| type | 名称 | payload |
|---|---|---|
| `0x10` | SUBSCRIBE | `u32 windowId`。再次发送即换订阅 |
| `0x11` | POINTER | `u32 windowId, u8 action, u8 button, f32 x, f32 y` |
| `0x12` | SCROLL | `u32 windowId, f32 x, f32 y, f32 dx, f32 dy` |

- `x`、`y`：相对窗口内容的位置，`0..1`，原点左上。
- `action`：`0` 按下，`1` 拖动，`2` 抬起。
- `button`：`0` 左键，`1` 右键。
- `dx`、`dy`：滚动量，单位为窗口的点。`dy > 0` 表示往下看更多内容（与触控板手指上推方向一致）。

## 发送端对输入的处理

1. 收到 POINTER 按下：把该窗口提到最前并激活其应用，再在对应屏幕坐标注入鼠标按下。
2. 拖动、抬起：在对应屏幕坐标注入拖动和抬起。
3. SCROLL：把光标移到对应位置，注入像素单位的滚轮事件。

键盘不经过本协议：实体键盘接在 Mac 上，窗口被点击获得焦点后直接接收输入。
