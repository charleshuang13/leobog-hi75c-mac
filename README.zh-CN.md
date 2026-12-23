# leobog-mac

在 macOS 上控制 **LEOBOG Hi75C Pro** 键盘的灯光 —— 有线 USB 和 2.4G 接收器都支持。

官方驱动 LEOBOG ONE（`OemDrv.exe`）是 Windows 专用的 MFC 程序。本项目通过 USB HID
厂商命令直接和键盘通信，用一个小型命令行工具 + 一个原生窗口应用取代官方驱动。
协议是结合 USB 抓包、社区开源项目的协议笔记，并在 macOS 真机上逐条实测确认的（详见
[PROTOCOL.md](PROTOCOL.md)）。

English: [README.md](README.md)

![screenshot](docs/screenshot.png)

## 直接下载（不用编译）

到 [Releases](https://github.com/charleshuang13/leobog-hi75c-mac/releases) 下载
`LEOBOG.app.zip`，解压后拖到「应用程序」即可（Apple Silicon / arm64，macOS 12+）。
app 内已经带了 libusb，不需要另外安装。

> 没有做 Apple 公证，第一次打开如果被系统拦，右键 → 打开，或者执行
> `xattr -dr com.apple.quarantine /Applications/LEOBOG.app`。

## 环境要求（自己编译 / 用 CLI）

- macOS（Intel 或 Apple Silicon）
- Python 3.9+（只用标准库 `ctypes`，无第三方依赖）——CLI 用
- `libusb`：`brew install libusb`
- 编译 GUI 需要 Xcode 命令行工具（`xcode-select --install`）

## 命令行用法

```sh
cd leobog-mac
chmod +x leobog.py
./leobog.py info
```

```
leobog.py info                          连接类型、型号、当前灯效 / 亮度（有线）
leobog.py effects                       列出灯效编号
leobog.py effect <id|name>              切换灯效                （有线）
leobog.py color <RRGGBB|#RRGGBB|R,G,B>  单色（有线：自定义模式 + 逐灯帧；无线：0x88 帧）
leobog.py brightness <0-9>              当前灯效亮度            （有线）
leobog.py perkey --all RRGGBB           所有灯刷同一色          （有线，会切到自定义模式）
leobog.py off                           关灯
```

## 图形界面

窗口应用源在 [`gui/`](gui/)（Swift + AppKit，无第三方 UI 依赖）：

```sh
cd gui
./build.sh          # 需要 Xcode 命令行工具 + libusb
open LEOBOG.app
```

界面包含：连接状态（有线 / 2.4G）、灯效下拉、亮度滑块、颜色选择器 + 预设色按钮、关灯。
`build.sh` 会把 `libusb-1.0.dylib` 一起打进 `LEOBOG.app/Contents/Frameworks` 并改写
依赖路径，编译产物不依赖系统里装的 libusb。

## 灯效编号

来自官方驱动的文本表，其中 2 / 3 / 19 / 20 已实测确认：

| id | 名称 | 说明 |
|---|---|---|
| 1 | 常亮模式 | 在这版固件里是按 7 色组画的静态彩虹 |
| 2 | 呼吸模式 | |
| 3 | 梦幻彩虹 | 多色循环（自动换色） |
| 4 | 一触即发 | |
| 5 | 雨中漫步 | |
| 6 | 彩虹轮盘 | |
| 7 | 涟漪扩散 | |
| 8 | 繁星点点 | |
| 9 | 踏雪无痕 | |
| 10 | 川流不息 | |
| 11 | 随波逐流 | |
| 12 | 如影随形 | |
| 13 | 正弦光波 | |
| 14 | 左右扫描 | |
| 15 | 旋转风车 | |
| 16 | 七彩瀑布 | |
| 17 | 花开富贵 | |
| 18 | 旋转风暴 | |
| 19 | 自定义模式 | 逐灯帧（0x08）只在这个模式下渲染 |
| 20 | 关闭 | |

## 有线 vs 2.4G —— 各自能做什么

| 功能 | 有线 `258A:010C` | 2.4G 接收器 `3554:FA09` |
|---|---|---|
| 读型号 / 配置 | ✅ feature report `0x06` | ❌ 没有配置通道 |
| 切换灯效 / 亮度 | ✅ 写配置块 | ❌（用键盘 Fn 键切，或插线一次设好） |
| 单色 | ✅ 自定义模式 + `0x08` 逐灯帧 | ✅ `0x88` 帧 —— **只在键盘处于自定义模式时有效** |
| 逐灯 RGB | ✅ `0x08` 帧（自定义模式） | ⚠️ 目前只解出实色填充 |
| 蓝牙 | ❌ 完全没有厂商通道 | ❌ |

> **无线注意点：**如果键盘不在 **自定义模式**（灯效 19），接收器会静默丢弃 `0x88` 帧。
> 插线执行一次 `./leobog.py effect self_define`，之后无线涂色才生效。

### macOS 上的坑（为什么用 libusb 而不是 IOHID）

在 macOS 上，IOHID 对厂商接口的 `IOHIDDeviceSetReport` 会返回成功，但报告根本到不了
设备；`IOHIDDeviceGetReport(feature 0x06)` 更是直接被设备 USB **STALL**
（`0xE0005000`）。所以本项目所有厂商命令都走 libusb 的裸控制传输
（`SET_REPORT` / `GET_REPORT`）。细节写在 [`PROTOCOL.md`](PROTOCOL.md)。

## 协议速览

- **有线** —— HID feature report `0x06`，520 字节：`[0]=06 [1]=cmd [2..3]=00 00
  [4..5]=01 00 [6..7]=len LE` + 数据（数据块结尾带 `5A A5`）。
  - `0x82`（sub=1）读型号 → `A3` = Hi75C Pro
  - `0x84` / `0x04` 读/写 128 字节配置块 —— **灯效 ID 在 payload 偏移 10**；
    每个灯效的参数从 64 起、每个 2 字节（灯效 e 的偏移 = `64 + 2*(e-1)`：亮度 0..9，
    然后是 `速度<<4 | 颜色模式`）
  - `0x8A` / `0x0A` 读/写 512 字节调色板（改调色板在常亮模式下**拿不到**单色，见 PROTOCOL.md）
  - `0x08` 写 378 字节 —— 逐灯 RGB，**交错排列** R,G,B × 126 颗灯（实际 90 颗，索引 0..89）；
    只在自定义模式下渲染，而且**必须连发几帧**（键盘会丢单帧）
- **2.4G 接收器** —— HID output report `0x13`，20 字节，checksum = `sum(bytes[0..18]) & 0xFF`
  放第 19 字节：`13 88 01 00 23 R G B 00…` 把每颗灯刷成同一颜色（要连发多帧，CLI 发 30 帧）。

完整记录在 [`PROTOCOL.md`](PROTOCOL.md)。

## 还没做

- 逐灯 LED 编号映射（哪个索引对应哪个键）和逐键配色配置
- 改键、宏、Fn 层、旋钮、固件升级
- 无线逐键流式刷色（`0x88` 的 `0x10|len` 分块模式）—— 未解出
- 电池查询命令（`0x4A`）—— Hi75C Pro 接收器不回复

## 致谢

协议知识来自这些开源项目以及对着硬件的一通乱试：

- [Zetsukae/leobog-hi75c-pro-patch](https://github.com/Zetsukae/leobog-hi75c-pro-patch) —— 有线 feature 0x06 笔记
- [khaivn1996/Hi75CProArtemisNativeRGB](https://github.com/khaivn1996/Hi75CProArtemisNativeRGB) —— 型号查询 / 逐灯帧布局
- [x0sman/better-hi75c-pro-driver](https://github.com/x0sman/better-hi75c-pro-driver) —— 2.4G `0x88` 协议
- [free-soldier28/Aula-Manager](https://github.com/free-soldier28/Aula-Manager) —— 同系列 Sinowealth/AULA 协议笔记

和 LEOBOG 官方无关、也没有任何绑定。用坏了别找我。

## 许可

MIT —— 见 [LICENSE](LICENSE)。
