# 青屿 (QingYu)

面向 Apple Silicon（macOS 14+）的原生 macOS Android 模拟器与多开管理器。基于 SwiftUI 与 AppKit 构建，针对多实例并发运行提供轻量化系统裁剪、实时性能监控、智能资源调度、单应用图形兼容适配以及无损存储扩容能力。

---

## 一、实现功能

### 1. 虚拟设备与多开管理
- **全生命周期控制**：支持 Android 15（ARM64）虚拟设备的创建、快速启动、冷启动、重启、关机、离线重命名与完整克隆复制。
- **多实例应用分发**：支持单机或批量安装 APK、跨在线实例提取并迁移已安装应用、同应用多开一键并发拉起，各实例拥有独立存储与应用状态。
- **连接安全校验**：自动分配独立控制台端口对（`5560–5585`），执行操作前双重核对模拟器控制台名称与 Android 系统属性，防止多实例端口冲突误操作。

### 2. 硬件定制与系统轻量化
- **精细化参数配置**：支持按实例独立配置 CPU 核数、运行内存、横竖屏方向、自定义分辨率、DPI、目标刷新率（30 / 60 Hz）与 GPU 渲染模式。
- **模板与预设体系**：内置标准配置与「多开轻量」模板，支持将任意参数组合另存为自定义模板并批量套用。
- **宿主去默认标识与外壳剥离**：自动封装独立的 `青屿模拟器.app` 宿主应用包（独立 Bundle ID 与专属图标），新建设备采用 `pixel_6` 硬件规格模板，默认去除模拟器手机外壳边框、默认开机动画及虚拟 SIM / 基带 / 虚拟场景等模拟器特征外设。
- **轻量运行优化**：一键裁剪冗余虚拟传感器与音频输入线程，并停用非必要的系统后台服务，降低多开场景下的宿主线程数与内存开销。

### 3. 图形渲染与兼容诊断
- **多渲染后端切换**：支持自动渲染、硬件加速（Vulkan）、SwiftShader 与 Lavapipe 软件渲染模式。
- **单应用图形驱动隔离**：支持按应用包名独立指定系统默认驱动、Android ANGLE 或原生 GLES，解决部分 3D 应用在桌面 GPU 虚拟化环境下的 ASTC 纹理缺失或画面黑屏问题。
- **屏幕预览与图形诊断**：支持实时抓取当前画面帧，以及一键导出包含分区容量、内存状态、SurfaceFlinger 渲染器信息与过滤后图形错误日志的本地诊断报告。

#### v0.4.3 游戏配置与本地规则

打开在线设备的应用列表，点击「游戏配置」查看当前版本码、镜像、推荐驱动、核数、内存、刷新率与验证场景。「选用推荐驱动」只改变面板选项。「应用并重启游戏」或「恢复系统默认并重启」会立即重启该应用，请先保存进度。硬件建议需要在设备设置中手动调整，刷新率不保证实际游戏帧率。

内置 SuperTuxKart（`org.supertuxkart.stk`）试用建议和 `com.example.astcgame` 测试示例，均未做真机认证。可在 `~/Library/Application Support/Island/compatibility.json` 写入以下格式的数组，重新打开面板即可读取。

```json
[
  {
    "package": "com.example.game",
    "minCode": 100,
    "maxCode": 199,
    "image": "system-images;android-35;google_apis;arm64-v8a",
    "driver": "angle",
    "cores": 4,
    "memoryMB": 2048,
    "refreshHz": 60,
    "scene": "冷启动进入主菜单，再检查首场战斗的纹理"
  }
]
```

- 包名与镜像必须完全一致。Android 15 AOSP 镜像使用 `system-images;android-35;default;arm64-v8a`。版本码上下界均包含端点，可分别省略。读取不到版本码时仅匹配无版本限制的规则。
- 驱动可填 `default`、`angle` 或 `native`，核数 1–8，内存 1536–8192 MB，刷新率 30 或 60 Hz，验证场景限单行 1–120 字。本地首条匹配规则优先。文件无效时面板会提示并回退至内置建议。
- 点击「诊断」会打开 `~/Library/Logs/Island/diagnostic-包名.txt`，同包名再次诊断会覆盖旧报告。报告汇总设备能力声明、进程日志异常和该包的 Java / Native 历史闪退线索。未确认能力不代表不支持。日志经过关键词过滤，分享前仍需检查隐私信息。
- 仅诊断前台应用时在内存中采样画面，间隔约 0.6 秒的两帧均接近全黑才提示疑似黑屏。加载过场和禁止截图的画面也可能触发提示。报告不保存截图。

### 4. 多开性能监控与智能调度
- **多维性能中心**：同屏展示整机资源（整机 CPU、整机 GPU、Mac 内存压力、Swap 交换变化）与各在线实例指标（实例 CPU、账面内存 `phys_footprint`、驻留内存 `RSS`、Android 可用内存、实时 FPS、P95 帧时间），支持多实例趋势折线对比与异常实例筛选。
- **动态后台节能**：自动识别模拟器窗口处于前台、后台可见、完全遮挡、最小化或隐藏状态，按状态分级请求后台目标帧率（15 / 10 / 5 FPS）与媒体静音，切回前台即时恢复。
- **错峰启动与负载保护**：支持自定义批量错峰启动间隔（0～60 秒）与非阻塞启动队列；整机 CPU / GPU 超限自动冷却等待，内存压力偏高或交换激增时自动暂停新增启动，并支持高负载下后台实例自动转入临时动态节能。
- **实例分组与多窗口排布**：支持实例分组及分组级策略（后台帧率、静音、专属错峰间隔、专属窗口布局）；提供「智能网格」「主副聚焦」「横向并排」「阶梯层叠」四种多显示器自适应窗口排列模式。

### 5. 存储扩容与快照管理
- **保留数据原地扩容**：支持 16 / 32 / 64 / 128 GB 容量档位，为已初始化设备提供关机状态下的无损原地扩容，内置五项安全预检、同卷自动备份、启动后容量实测核验以及失败自动回滚 / 手动回滚能力。
- **快照与空间回收**：分项统计数据镜像、系统叠层与快照占用；支持在线保存 / 恢复 / 删除命名快照、离线按指定快照启动、在线 `fstrim` 整理以及离线清理缓存叠层与压实 `qcow2` 镜像碎片。

---

## 二、实现方式与技术架构

### 1. 模块分层设计
项目采用 Swift Package Manager 管理，划分为三个独立 Target：

| 模块 | 职责说明 |
|---|---|
| `Engine` | 核心引擎层：封装 SDK/ADB 交互、AVD 配置解析、系统裁剪、指标采集、资源调度守卫、多窗口几何布局算法与离线磁盘扩容引擎 |
| `Island` | 原生客户端层：基于 SwiftUI + AppKit 构建设备工作台、多开性能中心、智能调度面板、存储快照管理界面及辅助功能窗口控制 |
| `IslandBench` | 命令行基准工具：提供多进程同步采样、SurfaceFlinger 帧时间去重统计、宿主线程 CPU 占比分析与核数/内存/刷新率单变量对照验证 |

### 2. 虚拟化调度与轻量化机制
- **独立应用包封装（`PlayerBundle`）**：复用 Android SDK Emulator（基于 QEMU 与 macOS `Hypervisor.framework`）执行 ARM64 硬件加速虚拟化；启动前在本地缓存目录动态构建 `青屿模拟器.app` 应用包（注入独立的 `CFBundleIdentifier`、`CFBundleName` 与专属 `Player.icns` 图标，其余运行资源通过符号链接按需引用），在不修改原始 SDK 文件的前提下替换宿主侧默认模拟器应用标识。
- **内存定额、外壳剥离与外设裁剪**：针对 Android 15 启动器默认抬高最低内存的行为，在 QEMU 参数尾部注入 `-qemu -m` 定额限制并配合系统内置 `zram` 压缩交换；开启轻量模式时自动写入 `showDeviceFrame=no` 去除模拟器设备外壳叠加，传入 `-no-sim` 及 `-ModemSimulator,-VirtualScene,-ScreenRecording` 剥离模拟器虚拟基带与虚拟场景组件，关闭摄像头与冗余传感器模拟，并通过 `pm disable-user` 停用非核心后台包（保留 WebView、输入法、桌面与 ANGLE）。

### 3. 低开销指标采集与窗口策略联动
- **宿主原生采集**：直接调用 macOS 底层接口——通过 `host_statistics(HOST_CPU_LOAD_INFO)` 计算整机 CPU，通过 `proc_pid_rusage(RUSAGE_INFO_V4)` 同步读取各实例 CPU 时间、账面内存与 RSS，通过 `IOKit` 读取 `AGXAccelerator` 整机 GPU 利用率，通过 `sysctl(vm.swapusage)` 与 `DispatchSource.makeMemoryPressureSource` 追踪交换空间与系统内存压力。
- **安卓侧合并采样**：将分区空间、`/proc/meminfo`、焦点窗口与 `SurfaceFlinger --latency` 合并至单次 ADB Shell 调用，并对已验证的前台渲染图层最多连续复用 9 轮，大幅削减高频图层枚举开销。
- **窗口可见性与动态限帧**：结合 `CGWindowListCopyWindowInfo` 矩形遮挡裁剪算法与 `AXUIElement` 最小化属性检测判定各窗口可见状态；经时间防抖确认后调用 Android `cmd game` 接口与媒体会话实施分级限帧与静音，同时将覆盖记录持久化至本地，确保异常退出后重连仍可无损恢复。

### 4. 单应用图形适配与多窗口几何排布
- **图形驱动注入**：通过维护 Android 全局设置 `angle_gl_driver_selection_pkgs` 与 `angle_gl_driver_selection_values`，以应用为单位开启基于 Vulkan 的 Android ANGLE 转换层，无需修改全局系统镜像即可按需兼容不同图形管线应用。
- **多屏窗口自动布局**：`WindowLayout` 引擎将 AppKit 屏幕可见区域（排除菜单栏与程序坞）统一转换至 macOS 辅助功能全局顶左坐标系，结合实例横竖屏宽高比计算有效画面面积最大的网格行列并预留侧边工具栏空间，采用「定位 → 缩放 → 再定位」规避屏幕边缘尺寸裁剪。

### 5. 离线磁盘扩容与容灾回滚
- **超级块与加密布局解析**：直接读取 `qcow2` 叠层链与 `ext4` 超级块二进制结构，自动校验 `0xEF53` 魔数、128 位 UUID、文件级加密特性位（`INCOMPAT_ENCRYPT`）以及 Android `fstab.ranchu` 声明的尾部保留区（如 `reservedsize=128M`），精确计算目标文件系统块数以保证 `dm-linear` 映射边界一致。
- **双引擎离线扩展与原子回滚**：扩容前先在同一磁盘卷建立备份快照，随后使用 `qemu-img convert` 与 `qemu-img resize` 合并叠层并扩展稀疏镜像；优先调用宿主 `e2fsprogs`（`e2fsck -pf` + `resize2fs -f`）离线直扩，当宿主工具版本不支持新加密特性位时自动启动无界面 Android 15 离线维护环境挂载未激活块设备完成扩展。全链路任一步骤校验不通过即刻原子回滚原始磁盘文件。

---

## 三、快速开始

### 环境要求
- Apple Silicon Mac（M 系列芯片），macOS 14.0 及以上
- Xcode 或 Xcode Command Line Tools（Swift 5.9+）
- Android SDK（包含 `emulator`、`platform-tools`、`cmdline-tools` 及 Android 15 ARM64 系统镜像；首次打开应用可通过内置引导脚本自动配置）

### 构建与运行

```sh
# 运行单元与集成模拟测试
./Scripts/swift.sh test

# 构建 Release 版本并生成本地签名的应用包
./Scripts/build.sh

# 启动青屿管理器
open dist/青屿.app
```

---

## 四、目录结构

```text
.
├── Package.swift          # SwiftPM 包定义（Engine / Island / IslandBench / EngineTests）
├── Sources/
│   ├── Engine/            # 模拟器控制、系统精简、性能采样、资源调度、窗口布局与磁盘管理核心实现
│   ├── Island/            # macOS SwiftUI 原生客户端界面与交互逻辑
│   └── IslandBench/       # 终端性能概览、单变量实验录制与离线报告工具
├── Tests/
│   └── EngineTests/       # 核心逻辑、调度策略、窗口几何与磁盘扩容回滚自动化测试套件
└── Scripts/               # 编译打包、图标生成、SDK 环境初始化与图形诊断脚本
```
