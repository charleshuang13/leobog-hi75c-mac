# LEOBOG Hi75C Pro — macOS 可控性笔记（2026-12-23 实测）

## 设备
- 有线：VID 258A / PID 010C，「Gaming Keyboard」，HID interface 1（HID class 03/00/00，INT IN ep 0x82 maxpkt 16）
- 2.4G 接收器：VID 3554 / PID FA09，「2.4G Wireless Receiver」，interface 1（usage page 0xFF02，report 0x13，输入输出各 19 字节，另有 7 字节 feature report 0x06）

## macOS 关键坑
- 走 IOHIDManager/IOHIDDevice（Swift/PyObjC）：SET_REPORT(feature 0x06) 返回成功，但
  **GET_REPORT(feature) 会被设备 STALL**（kUSBHostReturnPipeStalled 0xE0005000）。
- 解法：libusb 直接发 USB 控制传输
  - SET：bmRequestType 0x21, bRequest 0x09 (SET_REPORT), wValue 0x0306 (feature|id 6), wIndex 1, data 520 字节（含 report id）
  - GET：bmRequestType 0xA1, bRequest 0x01 (GET_REPORT), wValue 0x0306, wIndex 1, wLength 520
  - 实测 GET wLength 14 也返回 14 字节完整回复。
- 工具在 ~/.hermes/cache/scratch/leobog/：wiredreq（SET+GET 任意请求）、wiredprobe 等（临时目录，24h 会被清）

## 有线协议（feature report 0x06，520 字节）
- 包头 8 字节：[0]=0x06, [1]=cmd, [2]=0, [3]=0, [4]=1, [5]=0, [6..7]=数据长度 LE
- 数据块末尾带 trailer 5A A5（0x04 配置块、0x08 逐灯帧都带）

### 已验证命令
- 0x82 read 6（**payload[1] 必须为 1**，即 `82 01 00 01 00 06`）：读型号 → 回复 `06 82 01 00 01 00 06 00 03 00 00 00 00 A3`，A3 = Hi75C Pro
  （sub 字节为 0 时也会回 14 字节，但是 `00 10 00 00 00 00` 之类的别的数据，别拿错）
- 0x84 read 128：读配置块 → 8 字节头 + 128 字节 payload（结尾 5A A5），回复共 136 字节
- 0x04 write 128：写配置块（payload 原样改字段后写回）→ 立即生效
  - **payload[10] = 灯效 ID**（实测：2=呼吸，3=梦幻彩虹/多色循环，19=Self-define 自定义，20=关闭；用 Fn+\| 切灯效时就是它和 byte 9 在变）
  - **每灯效参数表在 64 起，每个灯效 2 字节，灯效 e 的偏移 = 64 + 2*(e-1)**：
    - byte0 = 亮度 0..9（实测改成 1 呼吸明显变暗）
    - byte1 = (速度<<4) | 颜色模式低 3 位（原始值大多 0x37 = 速度 3 + 7；19/20 是 0x44）
  - 注意：payload[17]、payload[18] 不是灯效字段（之前误改过，没作用，已恢复原值 0 和 1）
- 0x8A read 512：读调色板 → 520 字节回复（512 数据）；0x0A write 512：写调色板
  - 调色板前 21 字节 = 「颜色组 0」的 7 色：红 绿 蓝 黄 品红 青 白（`ff0000 00ff00 0000ff ffff00 ff00ff 00ffff ffffff`），后面每组 21 字节重复类似结构
  - ⚠️ **改调色板拿不到单色**：把 group 1 第一个颜色（21..23）改成绿色 → 常亮模式没变化；把 group 1 全部 7 个颜色全改绿 → 还是彩虹；把常亮模式颜色模式低 3 位从 7 改 0（0x37→0x30）→ 也还是彩虹。**结论：常亮模式（1）在这版固件里固定按 7 色组画静态彩虹，单色只能走 Self-define + 逐灯帧。**
- 0x08 write 378：逐灯直刷（**只在 Self-define 模式（effect=19）下生效**）
  - 378 字节 = 126 颗灯 × RGB，**交错排列（LED0 R,G,B, LED1 R,G,B, ...）**（前 90 颗灯是实际用到的，索引 0..89）
  - 实测全红：90 颗灯都设 FF 00 00 → 键盘全红 ✓
  - 平面排列（126 R + 126 G + 126 B）实测无效
  - 末尾 trailer 5A A5（data[376..377]）
  - **要重复发**：单帧/两帧可能只上色一部分（实测只红了几个键），连发 3 帧（150ms 间隔）稳定

### 生效流程（实测）
1. 0x84 读配置 → 改 payload[10]=19 → 0x04 写配置（切到 Self-define，默认是「一半白一半灭」）
2. 0x08 发逐灯帧 → 键盘立刻按帧上色

## 2.4G 无线（2026-12-23 打通）
- 链路本身没问题：按键走 dongle interface 1 的 boot keyboard 报告（8 字节，报告 id 0x04 之外还有 0x05 消费者键等）。
- **关键前提：键盘必须处于 Self-define 模式（effect=19）**。之前在「常亮」模式下发 0x88 全都没反应，切到 Self-define 后再发立刻生效（这是个坑，被卡了很久）。
- 帧格式：HID output report，report id **0x13**，20 字节（含 id），interface 1（usage page 0xFF02）。
  - **macOS 上必须走 libusb 控制传输**：SET_REPORT bmRequestType 0x21, bRequest 0x09, wValue **0x0213**, wIndex 1, data 20 字节（含 report id 0x13）。
    用 IOHIDDeviceSetReport(.output, 0x13, ...) 虽然返回成功，但**帧被吞掉没反应**（红绿对比实验证明，和无线的输入方向一样是 macOS HID 层的问题）。
  - checksum = sum(bytes[0..18]) & 0xFF 放 byte 19。
- **0x88 实色填充（已验证，红/绿/蓝都生效）**：
  `[0]=0x13 [1]=0x88 [2]=0x01(总包数) [3]=0x00(包序号) [4]=0x23(模式0x20|长度3) [5]=R [6]=G [7]=B [19]=checksum`
  （数据区 byte 8..18 补 0）
- 逐键流模式（[4]=0x10|len，payload = R,G,B,count,index...）**还未验证成功**；
  dongle 索引可能是 KeyLed-8（x0sman 项目），我们用 0..80 试过没生效，之后可再查。
- 电池查询命令 0x4A（13 4A 00...）Hi75C Pro 不回复，可能不支持。
- **0x88 要连着发**：实测 3 帧（50ms 间隔）没反应，30 帧（60ms 间隔）才稳定生效——键盘/接收器会丢帧，必须持续刷。

## 未打通
- 逐键流模式 0x88（见上）——目前只掌握实色填充
- 改键/宏/Fn 层/旋钮/固件升级：未开始

## 参考
- Zetsukae/leobog-hi75c-pro-patch（PROTOCOL.md，有线 0x06 帧格式）
- khaivn1996/Hi75CProArtemisNativeRGB（ModelQuery / RgbHeader / ModelResponseIndex=13 / MaxRawLedIndex=89）
- x0sman/better-hi75c-pro-driver（2.4G dongle 0x88 协议）
