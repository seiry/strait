<p align="center"><img src="docs/images/icon.png" width="128" alt="Strait 图标"></p>

<h1 align="center">Strait</h1>

<p align="center"><a href="README.md">English</a> · 简体中文</p>

<p align="center"><a href="https://github.com/seiry/strait/actions/workflows/build.yml"><img src="https://github.com/seiry/strait/actions/workflows/build.yml/badge.svg" alt="Build"></a></p>

一个原生的 macOS 菜单栏应用：按显示器的物理尺寸和实际摆放位置在屏幕之间移动光标，而不是按 macOS
排列显示器用的像素网格。纯 Swift 和 SwiftUI 编写，没有任何依赖。支持 macOS 14 及以上；在 macOS 26
及以上，编辑器和图标会使用 Liquid Glass（液态玻璃）效果。

它是对 [LittleBigMouse](https://github.com/mgth/LittleBigMouse) 思路的独立重写，从零写起，详见[致谢](#致谢)。

![布局编辑器：显示器页](docs/images/editor-display-zh-Hans.png)

![布局编辑器：跨屏行为页](docs/images/editor-crossing-zh-Hans.png)

## 功能

- **按物理尺寸跨屏**：显示器按毫米摆放，光标从一块屏出去，会在同一物理高度进入下一块屏，不受分辨率
  和缩放影响。
- **边框补偿**：每台显示器可以设置边框宽度，斜着移动时光标会按原来的斜率越过两屏之间的缝隙。
- **边缘阻挡**：物理上旁边没有显示器的边就是一堵墙，即使 macOS 的排列允许光标过去。
- **角落容差**：差一点没对上邻屏的角（距离可调，单位 mm），仍然可以跨过去。
- **循环**：从整个布局的最外侧出去，会从对侧回来（左右、上下可分别开关）。
- **边界阻力**：只有朝边界移动的速度达到你设的值（按屏幕实际尺寸算的毫米/秒，取最近 50 毫秒的平均）
  才会跨屏；慢慢靠过去会停在边上，方便点到边缘的东西。按住 Control 可以立即穿过。
- **跨回防抖**：刚跨过去的一小段时间内（默认 0.25 秒）不能从原路跨回，在边界附近轻微移动时光标不会在
  两块屏之间来回跳。停在边上时的回拉幅度不到一个像素，光标不会抖。
- **观看距离补偿**：离你更远的屏会按比例缩放，让它看起来一样大。
- **布局编辑器**：在画布上拖动显示器，边缘自动吸附，可以跨屏的边会高亮；尺寸、边框、距离和所有跨屏
  选项都在玻璃检查器里，配有滑条和详细说明。应用运行时再次打开它会直接弹出编辑器，方便菜单栏图标被
  隐藏的时候使用。
- **按布局调整系统排列**：让 macOS 的显示器排列跟随物理布局，跨屏拖动窗口时落点也符合预期。
- **Windows 手感**（可选，独立标签页）：给你选中的鼠标套上 Windows 的指针加速曲线，滚轮也按 Windows 的
  行数滚动。详见下文。
- 英文和简体中文界面；登录时自动打开；在菜单栏中启用或停用。

## Windows 手感

「Windows 手感」标签页（菜单栏里两项各有开关）让滚轮鼠标用起来和在 Windows 上一样。两项默认都关闭。

- **指针**：Windows 11 的「提高指针精确度」曲线，依据
  [windows-pointer-linux](https://github.com/junaga/windows-pointer-linux) 对 `win32kbase.sys` 的审计：
  注册表默认的 `SmoothMouseXCurve` 和 `SmoothMouseYCurve` 节点，用 Q16 定点数乘以「指针速度 / 10」和
  「显示器 DPI / 120」（DPI 限制在 96 到 480）。速度滑条用的是注册表 `MouseSensitivity` 的值（1 到
  20；设置里 11 格滑条的第 n 格是 2(n−1)，默认 10）。
- **由 macOS 自己执行**：Strait 把这些节点作为指针加速表（`HIDPointerAccelerationTable`，查表算法，
  关闭线性缩放，`HIDMouseAcceleration` 设为 1.0）写进选中鼠标的 HID 服务。之后由 macOS 自己的 HID
  过滤器在原生指针走的那条路上逐报告套用曲线：没有事件拦截，也不强制挪动光标。这张表从原点开始分段
  线性、超出最后一个节点按最后一段延伸，和 Windows 一样，所以横竖方向的每个报告和 Windows 完全一致
  （实测每个报告误差在 0.004 点以内）。剩下三处小差别：macOS 按 `hypot` 计算斜向报告的长度，而不是
  `max + min / 2`（45° 时约差 6%）；升到更高曲线段的那一个报告不做两段平均；保留小数点位，而不是
  整像素加余数。
- **Karabiner**：Karabiner-Elements 修改某只鼠标时，会独占它并通过自己的虚拟指针重放移动，所以表也会
  写到「Karabiner DriverKit VirtualHIDPointing」上，对 Karabiner 接管的所有鼠标生效。
- **维护**：Strait 每半秒检查一次，macOS 重置设备（系统设置、睡眠唤醒、重新插拔、Karabiner 重启）
  后会把表装回去。关闭此功能或退出应用时恢复线性缩放和系统设置里的跟踪速度。设备上的表只能替换、不能
  删除，所以如果系统设置里开着「指针加速」，Windows 曲线会一直留到鼠标重新连接。触控板不受影响。
- **显示缩放**：「和 macOS 一样大」假设 Windows 的界面大小和 macOS 一样，光标在每块屏上走过的点数
  相同；选定一个 Windows 缩放（100 % 到 200 %）则按物理像素移动，用光标所在屏幕的像素密度。
- **滚轮**：Windows 没有滚轮加速，每格固定滚动若干行（默认 3 行）。Windows 上的 Chrome 每行滚
  100/3 像素，macOS 上的 Chrome 和 Safari 按 `FixedPtDeltaAxis1` 每行滚 40 点，所以 3 行 Windows
  换算成 2.5 行 Mac：100 点。只改写一格一格的滚轮事件，连续滚动（触控板、妙控鼠标）保持原样。另有一个
  Windows 没有的可选项「快速连滚时加速」，在一次快速连滚里逐步增加行数。

## 安装

每次推送到 `main` 都会自动发布一个版本，版本号是构建时间，格式为 `YYYYMMDDHHmm`（东八区），例如
`202612062315`。从[最新版本](https://github.com/seiry/strait/releases/latest)下载
`Strait-<版本号>.zip`，解压后把 `Strait.app` 移到「应用程序」文件夹。

发布包只有临时（ad hoc）签名，没有经过公证，所以 macOS 会拦下第一次启动：先打开一次，然后到「系统
设置 > 隐私与安全性」里点「仍要打开」（或者运行
`xattr -dr com.apple.quarantine /Applications/Strait.app`）。按提示授予辅助功能权限；临时签名的版本
每次更新后都需要重新授权。

## 构建

构建需要 Xcode 26 或更新版本（需要 Liquid Glass 的 SDK，以及用 `actool`、`ictool` 编译
`Resources/AppIcon.icon` 里的 Icon Composer 图标）。

```sh
scripts/build-app.sh            # 生成 build/Strait.app、build/strait-e2e 和 build/strait-feel-e2e
cp -R build/Strait.app /Applications/
open /Applications/Strait.app
```

Strait 的事件拦截需要辅助功能权限（系统设置 > 隐私与安全性 > 辅助功能），菜单里有直达入口。

### 签名

macOS 会把辅助功能授权绑定到代码签名上。临时签名每次构建都会变，所以每次都会丢失授权。如果登录钥匙
串里有名为 **Strait Local Signing** 的证书，`build-app.sh` 会用它签名，重新构建后授权依然有效。在
「钥匙串访问」里创建一次即可（证书助理 > 创建证书，类型选「代码签名」）。

## 配置

`~/Library/Application Support/Strait/config.json` 保存布局和选项，编辑器会写入它，应用会在它变化时
自动重新读取。旁边的 `status.json` 记录正在运行的应用看到的状态。显示器按 UUID 匹配；新接入的显示器
会先放在系统排列中相邻的位置，尺寸按分辨率估算，之后可以在编辑器里修改。

## 语言

Strait 支持英文和简体中文，按系统的语言偏好顺序自动选择，两者都不匹配时使用英文。如果只想给 Strait
单独指定语言，可以在「系统设置 > 通用 > 语言与地区 > 应用程序」里设置。

代码里的 key 是英文，每种语言对应一份 `Resources/<语言>.lproj/Localizable.strings`。要添加新语言，
复制 `en.lproj` 并翻译其中的值。`scripts/check-strings.sh` 会在任何一份表缺少代码里的 key，或者留有
已废弃的 key 时报错；CI 每次推送都会运行它。

## 端到端测试

`build/strait-e2e` 会通过正在运行的应用驱动真实的光标（需要给终端授予辅助功能权限），逐项检查
[docs/failure-modes.md](docs/failure-modes.md) 里列出的失败模式。它会先备份配置和光标位置，在结束或
按 Ctrl+C 时恢复。运行期间请不要碰鼠标。

```sh
./build/strait-e2e build/e2e-report.json
STRAIT_E2E_ONLY=corner-within,corner-beyond ./build/strait-e2e build/e2e-one.json
```

这些场景假设两台显示器左右并排；只有一块屏时，两套测试都会在旁边加一块 1920×1080 的虚拟显示器（私有
`CGVirtualDisplay`），结束时移除。

`build/strait-feel-e2e` 在 macOS 实际执行的地方检查 Windows 手感：用 `hidutil dump services` 读出每个
HID 服务的加速器，把表的分段和一份独立实现的 Windows 节点对照，覆盖选中的鼠标、Karabiner 独占时的
虚拟指针、改设置之后、设备在 Strait 背后被重置之后。它还检查 Strait 没有 HID 层的指针拦截、其他设备
的加速器不变、关闭后恢复系统设置的速度，以及应用实际收到的滚轮行数。它不移动光标，等到 2 秒内没有
真实的鼠标移动才开始，结束时恢复配置。

不跑测试时想快速看一眼，`scripts/pointer-accelerators.py` 列出 macOS 给每个指针服务用的加速器；
鼠标那一行是 `IOHIDTableAcceleration`，就说明 Windows 曲线已经装上。

在配置文件夹里创建一个名为 `trace` 的文件，应用会把最近 300 次路由判断写入 `trace.json`。

## 致谢

没有 [Mathieu Grenet](https://github.com/mgth) 的 [LittleBigMouse](https://github.com/mgth/LittleBigMouse)
就没有 Strait。它的思路和功能都来自那里：以毫米为单位的物理布局、边框补偿、边缘阻挡、角落容差、循环
和边界阻力。也感谢 [alextirgard00n](https://github.com/alextirgard00n/LittleBigMouse-Mac)，他的 macOS
移植让这个思路在 Mac 上跑了起来。谢谢你们。

Strait 不是移植，也不是分支。它是用 Swift 从零写起的独立实现，不包含 LittleBigMouse 或其 macOS 移植
的任何代码，只参考了它们公开的功能说明。重写的原因很简单：LittleBigMouse 在 macOS 上要带一整套 .NET
运行时，而一个全天运行的光标工具应该是一个小巧、没有依赖的原生应用。Strait 与 LittleBigMouse 项目没
有任何隶属或背书关系。

在 Strait 之前，作者用过 [Traian Svinti](https://github.com/svintit) 的
[macos-mouse-crossing](https://github.com/svintit/macos-mouse-crossing)（MIT 协议）：一套 Hammerspoon
工具，用一个小小的 C 模块按物理毫米换算光标位置。用它的那段时间在这张桌子上验证了这个思路，而在它
上面的改动也换来了 Strait 赖以成立的经验：在 HID 层拦截事件挡不住停在边上的光标，会话层拦截可以。
Strait 同样不包含它的代码。谢谢。

Windows 指针曲线依据 [windows-pointer-linux](https://github.com/junaga/windows-pointer-linux)（BSD-3-Clause
协议）公开的 Windows 11 审计记录。Strait 的 Swift 实现按那份说明编写，并与它的引擎逐个报告对照验证过。

## 许可

Strait 以 [MIT 协议](LICENSE)发布。

LittleBigMouse 使用 GPL-3.0 协议。Strait 与它没有共享任何代码，因此不受其协议约束；上面的致谢是出于
对原作的尊重，而非许可要求。
