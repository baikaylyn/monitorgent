# MonitorGent · 开发与构建文档

> 面向接手的人（或 AI）：这里记录**怎么把数据读出来**、**为什么这么写**、**出问题怎么查**。
> 版本 0.4 ｜ 2026-11-22 ｜ 实测机型 MacBook Air M4 / macOS 15.6 / 16 GB

---

## 一、整体结构

```
菜单栏(NSSStatusItem)
   └─ 点击 → NSPopover → MGPanelView（自绘）
                             ▲
                    MGSampler（串行队列，dispatch timer）
                    ├─ MGSMC        温度、PDTR/VD0R/ID0R 功率
                    ├─ MGEnergy     IOReport Energy Model → 功率分解
                    ├─ IOKit        电池属性 + PowerTelemetryData
                    └─ sysctl/mach  内存压力、CPU 负载
```

采集在后台串行队列完成，最后切回主线程回调 `samplerDidUpdate:`；
面板打开时会额外 `sampleOnce` 同步采一帧，避免刚点开看到空曲线。

---

## 二、数据从哪来（踩过的坑都在这）

### 1. SMC：温度

打开 `AppleSMC` 服务后，通过 `IOConnectCallStructMethod`（selector 2）收发 80 字节的
`SMCParamStruct`。三个关键 `data8`：

| 值 | 含义 |
|---|---|
| 5 | 读键（kSMCReadKey） |
| 8 | 按索引取键名（kSMCGetKeyFromIndex），用于枚举 |
| 9 | 取键信息（kSMCGetKeyInfo），拿类型与长度 |

温度键按前缀分组，同组取最大值：

| 前缀 | 含义 | 本机数量 |
|---|---|---|
| `Tp` | CPU 性能核 | 39 |
| `Te` | CPU 能效核 | 16 |
| `Tg` | GPU | 18 |
| `TB` | 电池 | 3 |
| `TH` | SSD | 2 |
| `Tm` | 内存 | 1 |
| `TW` | 无线 | 1 |

**坑一：键名随芯片变化。** 不要写死 `Tp01`，要枚举后按前缀归组，读不到就跳过。
枚举一次即可（本机约 2500 个键，逐个查 keyInfo 要几千次 IPC），之后每秒只读值。

**坑二：类型不止 `flt`。** 温度常见 `flt`(4B) 与 `sp78`(2B, 有符号 16.16) 两种，
`MGSMCValue` 里两种都处理；顺手支持了 `fpe2` / `ui8..32` / `si8` / `si16` / `flag`。

**坑三：过滤离谱值。** 有些 `T*` 键不是温度，解出来会得到 -100 或 800，按 -20…150 丢弃。

### 2. 功率：SMC 为准，遥测只兜底

**(a) 适配器输入功率——SMC `PDTR`**

`AppleSmartBattery` 里有一组看起来很正统的遥测：

| 键 | 本机实测 | 单位 |
|---|---|---|
| `SystemPowerIn` | 23729 | mW，**名义上的实际输入功率** |
| `SystemLoad` | 23729 | mW |
| `SystemVoltageIn` | 19775 | mV |
| `SystemCurrentIn` | 1201 | mA |

**坑零（最坑的一个）：这组值会冻住。** macOS 26 / M4 上实测连续 8 秒一个字节都不变，
`BatteryData.AdapterPower`、`BatteryData.SystemPower` 也一样冻。面板上那个一直停在
13.4 W 的「适配器输入」就是它。V0.9.1 起改为读 SMC：

| SMC 键 | 含义 | 本机实测 | 刷新 |
|---|---|---|---|
| `PDTR` | 适配器输入功率 W | 9.2 – 29.0 | **每读必变** |
| `VD0R` | 适配器电压 V | 19.7 – 19.9 | 实时 |
| `ID0R` | 适配器电流 A | 0.46 – 1.47 | 实时 |

三者完全自洽：实测 `PDTR == VD0R × ID0R`，误差 < 0.05 W。
顶部的「适配器 19.8 V · 0.88 A」和概览页大字「整机功率」都来自这里。

**`PSTR` 是陷阱，别当系统侧功耗用。** 它看着像「系统总功耗」（数值也在 10–29 W 之间晃），
但实测与**上一个采样周期的 `PDTR` 一位不差**（25.77 → 25.77、9.17 → 9.17），
本质是输入功率的回声，只是滞后 1 秒。系统侧功耗用「输入 − 充入电池」算，
不充不放时它就等于输入——这时「系统负载」和「适配器输入功率」显示同一个数是对的。

**(b) SoC 分解——IOReport `Energy Model`**

IOReport 是私有框架，`dlopen("/usr/lib/libIOReport.dylib")` 后取符号：

```
IOReportCopyChannelsInGroup          "Energy Model"
IOReportCreateSubscription
IOReportCreateSamples
IOReportCreateSamplesDelta
IOReportChannelGetChannelName / GetUnitLabel / IOReportSimpleGetIntegerValue
```

流程：订阅一次 → 存第一帧 → 每次取样时对新旧帧做 delta → 逐通道读整数 → 换算成功率。

**坑四（最容易错）：单位混着来，而且要除以真实间隔。**
同一份 delta 里，`CPU Energy` 是 `mJ`，`GPU Energy` 可能是 `nJ`，`GPU` 又是 `mJ`。
所以必须按 `unit` 分别乘 `1e-3 / 1e-6 / 1e-9`，再除以 **实际经过的秒数**（`CACurrentMediaTime()` 差值），
不能假定就是 1 秒——刷新间隔改成 2 秒时假定 1 秒会让功率翻倍。

**坑五：别重复累加。** `CPU Energy` 已经等于 `PCPU + ECPU`，
而 `PCPU1..3` 又是 `PCPU` 的子通道。逻辑是：

1. 有 `CPU Energy` 就用它；
2. 否则 `PCPU + ECPU`；
3. 否则才退到 `PACC*` / `EACC*` 叶子累加。

GPU 同理：`GPU Energy` 优先，其次 `GPU`；`GPU SRAM` 不并入。ANE/DRAM 按同规则。

**坑六：首帧无效。** `start` 后先取一帧当基准，第一个 tick 之后才有意义；
间隔小于 50 ms 直接丢弃，否则噪声会爆表。

**(c) 功率分流图（概览页）**

`MGDrawPowerFlow`（`MGPanelView.m`）画一个迷你桑基图：左侧一条输入母线，
右侧按瓦数分给 CPU / GPU / ANE / DRAM / 其他 /（充电时）电池，带宽 ∝ 瓦数。

- 分类色：CPU 蓝 `#5CB8F7`、GPU 紫、ANE 橙、DRAM 青、其他 灰、电池 绿
- 「其他」= 输入 − SoC，吸收屏幕 / SSD / 风扇 / 转换损耗，**残差归它**，
  这样各分支相加正好等于顶部大字，不会出现「加起来比标题大 1 W」
- 小项（GPU 0.2 W）给 3 pt 最小可见高度，再按比例从不小于下限的项里扣回总高
- 标签按节点中心对齐，并强制 14 pt 最小行距；**到底时整排上移而不是夹住最后一个**
  （早期边画边夹，最后两行会挤在同一条线上，还会压到下面的注释）

### 3. 电池

`AppleSmartBattery` 属性，几个容易读错的：

| 键 | 实测 | 注意 |
|---|---|---|
| `Temperature` | 3012 | **单位 0.1 K**：`/10 - 273.15 = 28.05 °C` |
| `Voltage` | 12351 | mV |
| `Amperage` | 0 | mA，充电为正 |
| `CurrentCapacity` | 74 | 已经是百分比 |
| `AppleRawMaxCapacity` | 4696 | mAh，算健康度用它 |
| `AppleRawCurrentCapacity` | 3426 | mAh |
| `DesignCapacity` | 4629 | mAh |
| `MaxCapacity` | 100 | 新机型这里是**百分比**，别当容量用 |
| `TimeRemaining` / `AvgTimeToFull` | 65535 | 65535 表示未知，要过滤 |

健康度 = `AppleRawMaxCapacity / DesignCapacity`（本机 101.4%）。

**坑七：接着电源但没在充电时，`Amperage` 是 0。**
限充工具（如 AlDente）把电量压在 74% 后不再充，此时电池功率就是 0 W。
面板显示「电池 +0.00 W」是正确的，整机功耗要看 `SystemPowerIn`。排查时别误判成采集失败。

### 4. 内存压力

```
hw.memsize                         总量
host_statistics64(HOST_VM_INFO64)  wire / compressor / internal / external 页数
kern.memorystatus_vm_pressure_level 1 正常 2 偏紧 4 危急
vm.swapusage                       交换区
```

已用 = `internal(app) + wired + compressed`，与活动监视器的「已用内存」口径接近但不完全等价
（活动监视器会扣掉可清除页），差异通常在几百 MB 级，用于趋势观察足够。

### 5. CPU 负载

`host_processor_info(PROCESSOR_CPU_LOAD_INFO)` 拿每个核的 tick 计数，与上一帧做差，
`busy/(busy+idle)`。**用完必须 `vm_deallocate`**，否则每秒泄漏一小块。

---

## 三、面板绘制

单视图 `drawRect:` 手绘，不用 NSStackView——指标要精确对齐，堆视图反而难控。

**布局模型**：一个 `y` 游标自顶向下走，`draw = NO` 时只走算术不落笔，
`fittingSizeForSnapshot:` 就是靠这趟空跑得到高度的。

**每张卡的固定顺序**（顺序错了就会盖住内容）：

```objc
const CGFloat titleH = 16, ...;                       // 1. 先算高度
CGFloat cardH = kMGCardPad + titleH + ... + kMGCardPad;

CGFloat cardTop = y;
if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));   // 2. 再铺底色
CGFloat cy = cardTop + kMGCardPad;

... 画内容，cy += 与上面常量一致的量 ...                    // 3. 最后画内容
y = cardTop + cardH + kMGGap;
```

> 曾经把 `MGDrawCard` 放在内容之后，结果卡片底色把文字全盖了。改间距时
> **高度常量与 `cy +=` 序列必须同步改**，这是这套写法的唯一代价。

**颜色**：只用语义色 + 状态色。文字一律 `labelColor` / `secondaryLabelColor` /
`tertiaryLabelColor`；卡片底与轨道用 `NSColor colorWithName:dynamicProvider:` 按浅色深色给不同 alpha，
深浅两套外观共用一份代码。

**趋势图** `MGDrawSparkline`：三条参考线 + 渐变面积（`NSGradient`，angle `-90` 配合翻转坐标系）
+ 1.8 pt 亮线 + 末端圆点；点数不足 2 时不画线，改显示「采集趋势中…」。

---

## 三·五、菜单栏压力胶囊

菜单栏图标不是 SF Symbol，而是自己画的**内存压力胶囊**（`MGStatusIcon.m` 的 `MGDrawGaugePill`）：
竖向圆角胶囊描边，内部透明，压力色从底部往上填充，填充高度 = 当前显示的指标。

- 液柱高度 = 当前显示的内存指标（选「内存压力 %」时用 `(wired+compressed)/total`，否则用占用率）
- 颜色 = `kern.memorystatus_vm_pressure_level`：1 绿 / 2 黄 / 4 红，与活动监视器同色
  （`#34C759` / `#FFCC00` / `#FF3B30`，写死 sRGB，**不要**改用 `NSColor.systemGreenColor` —— 离屏上下文没有 appearance，动态色可能解析成 dark 变体）
- 尺寸 16 pt 高、宽 = 高度 × 0.46（参考图比例），描边 `h × 0.052`，非翻转坐标系，从底部向上填充
- 里面**不铺轨道底色**（参考图胶囊内部是透明的），只留描边；描边深色菜单栏用白、浅色菜单栏用深灰

两个必须注意的点：

1. **`isTemplate` 必须为 NO**。模板图会被菜单栏染成单色，彩色液柱就废了。
2. **按 backingScaleFactor 自己出位图**（`NSBitmapImageRep` + `NSGraphicsContext`）。
   直接 `lockFocus` 在 Retina 上会发虚，菜单栏这种小尺寸尤其明显。

液柱高度和右侧数字**必须描述同一个量**。早期版本环长画压力、数字写占用，
出现「环 40% / 数字 80%」，用户第一反应是数据错了。

## 三·六、CPU 频率与网络指标

### CPU 集群频率

Apple Silicon 没有 `hw.cpufrequency`。唯一可靠来源是 IOReport 的 DVFS 驻留：

1. 订阅 `CPU Stats` 组，取子组 **`CPU Complex Voltage States`** 下的 `PCPU` / `ECPU` 通道。
   同组里还有一个 `Core Performance Level` 的同名通道，状态数多一个（含 IDLE），
   **必须按子组过滤**，否则状态数与频率表对不上。
2. 每个通道是一串性能状态 `V0…Vn`，驻留计数单位是 24 MHz tick（`hw.tbfrequency`）。
3. 两次采样做差，按状态对应的频率加权平均。

频率表在**设备树平面**的 `pmgr` 节点（`AppleARMIODevice`）上，属性名 `voltage-statesN-sram`，
内容是 `(频率, 电压)` 的 32 位对。注意两点：

- 必须用 `IORegistryEntryCreateIterator(root, kIODeviceTreePlane, kIORegistryIterateRecursively)`，
  只查 IOService 平面是读不到这些属性的。
- 键名随芯片变化（M4 上是 `voltage-states1-sram` = E 核 8 档 900–2892 MHz、
  `voltage-states5-sram` = P 核 20 档 912–4464 MHz），所以**按状态数匹配**而不是写死键名。

状态序号与表的对应方向实测确认：空载驻留在 V0、满载在 Vn，表是升序，故 **V0 = 最低频、正序对应**。
满载实测算出 4416 MHz，与 M4 P 核睿频 4464 MHz 吻合。

> GPU 频率做不到：`GFX` 组的 `power state` 只有 6 个近乎 ON/OFF 的状态，
> `IOAccelerator` 也没有时钟字段。面板因此只展示 GPU 核心数、利用率、显存与屏幕刷新率。

### 延迟（ping）

macOS 允许普通用户用 `SOCK_DGRAM + IPPROTO_ICMP` 发 Echo，不必 root，也不必 fork `/sbin/ping`。

坑：**回包里带 IP 头**（首字节 `0x45`），必须先按 IHL 跳过再解析 ICMP，
否则 `icmp_type` 读到的是 69，永远判成失败。

### 公网 IP

唯一的对外请求。多接口兜底（`ipinfo.io` → `ifconfig.me` → `ddns.oray.com` → `ipify`），
结果写 UserDefaults 并缓存 10 分钟。URL 顺序按国内实际可达性排过，`myip.ipip.net` 在部分网络下 SSL 握手失败。

## 三·七、动效

动效不是给每个控件加动画，而是两件事：

1. **数值缓动**：`easedSnapshot` 每帧把上一次的快照向新值靠拢（指数缓动），
   绘制层拿到的永远是一个"中间态"的快照。好处是 layout 代码一行都不用改。
2. **入场/切页**：`_reveal`（弹出）与 `_pageReveal`（切页）两个 0→1 的进度，
   驱动整体透明度、9px 上移、以及环形仪表的弧长扫入。

由 60fps `NSTimer` 驱动，**面板关闭时必须 `setAnimating:NO`**，否则在后台空转；
稳定 0.4 秒后自动降到 30fps，只保留趋势图末端的呼吸点。

## 三·八、卡片悬停展开

鼠标停在哪张卡上，那张卡就向下长出 2~3 行专项数据（像 Stats / iStat 的交互），
同时套一圈本色描边。不做整页跳转，只把「这张卡的细节」就地摊开。

**高度是瞬时变的，只有内容是淡入的。** 展开高度由 `hoverExtraForCard:key cells:N`
算出（N = 单元格数，两列一行），改尺寸会走 `onLayoutChanged` 重设 `popover.contentSize`；
如果高度也逐帧动画，就是每秒几十次改窗口尺寸，面板会明显发抖。所以 `_hoverDetailT`
只作用于正文透明度。

**`mouseExited` 不能无脑收卡。** 面板因展开而改尺寸时，AppKit 会在光标其实还在视图内
的情况下补发一次 `mouseExited`。照单全收就会出现「展开一下、自己收回去」的抽动。
现在的做法是先 `NSPointInRect(p, self.bounds)` 判断是否真的离开。

**行数必须和内容对得上。** 最早把 6 个单元格的卡片按 4 个算，附加高度少了一行，
最后一行直接压在卡片下边框上。现在绘制端用 `bottom:` 定位、内部按 `cells.count`
自己往上推，`hoverExtraForCard:` 用同一个 `(cells+1)/2`，两边不会再各算一套。

**长值只截断，不压标签。** 每格右半边固定留给数值（标签占 62 pt），超出就省略号；
「进程名 + 数值」在半列里放不下时只留数值，名字看上面的榜单。

验证：`--hover-selftest` 会模拟「进入功率卡 → 高度 +60 → 视图内 mouseExited 不收卡 →
换到温度卡 → 原卡收回 → 真离开恢复 → 页签行不展开」，全部断言不依赖窗口服务器。
出图用 `MG_HOVER_CARD=ov.power --render-panel`。

## 四、验证手段（重要）

没有 GUI 交互也能验：

```bash
# 1. 数据对不对
./build.sh --selftest

# 2. 排版对不对（页码 0 概览 / 1 内存 / 2 电池 / 3 I/O / 4 传感器）
./build/MonitorGent --render-panel /tmp/dark.png 1
./build/MonitorGent --render-panel-light /tmp/light.png 0

# 3. 菜单栏图标三档配色
./build/MonitorGent --render-icons /tmp/icons.png

# 4. 卡片悬停展开（命中测试 / 高度变化 / 误退出，不需要窗口服务器）
./build/MonitorGent --hover-selftest
MG_HOVER_CARD=ov.power ./build/MonitorGent --render-panel /tmp/hover.png 0

# 5. 真机菜单栏效果
MG_DEBUG_POPOVER=1 ./MonitorGent.app/Contents/MacOS/MonitorGent &
screencapture -x /tmp/screen.png
# 面板位置可从日志里的 [debug] popover shown 拿到，按屏幕坐标裁剪即可
```

`--render-panel` 会真的采一帧并合成 60 点历史，走的是与线上完全相同的绘制代码，
所以图里看到的就是用户看到的。**注意**：直接跑 `build/MonitorGent`（不在 bundle 内）时
`imageForResource:@"AppIcon"` 返回 nil，表头会画兜底的纯色块；要验图标得跑 `.app` 里的可执行文件。

---

## 五、构建与签名

```bash
./build.sh        # clang -fobjc-arc -O2 -mmacosx-version-min=13.0 → MonitorGent.app
./make-dmg.sh     # → build/MonitorGent-0.1.dmg
```

- 框架：`Cocoa` `IOKit` `CoreFoundation` `QuartzCore`（IOReport 运行时 dlopen，不链接）
- 签名优先用 `AgentDeck Local Signing`（与开发台其他应用同一张本机证书，重编不掉权限），
  找不到则回退 ad-hoc
- `build.sh` 原地覆盖 bundle，**不 `rm -rf` 整个 app**：安全删除机制会把它挪进废纸篓留残影

---

## 六、排障

| 现象 | 原因 | 处理 |
|---|---|---|
| 菜单栏没有图标 | 被 Ice 等工具收纳进折叠区 | 在 Ice 里把 MonitorGent 设为常显 |
| 自检打印「SMC 不可用」 | 极少数机型/版本不给用户态开 SMC | 温度整卡会隐藏，其余指标仍可用 |
| 自检打印「IOReport 不可用」 | 系统更新改了私有符号 | 功率只剩整机数值，无 CPU/GPU 分解 |
| CPU 功率是 0 | 首帧被丢弃 | 等一个刷新周期即恢复 |
| 电池功率恒为 0 | 接着电源且未充电（held 74%） | 正常，看整机功率 |
| 功率数字长时间不动 | 读了 `PowerTelemetryData`（会冻住） | 改用 SMC `PDTR` / `VD0R` / `ID0R`，`--watch` 验证 |
| 面板出现空白条 | 卡片高度常量与 `cy +=` 不一致 | 对照第三节的顺序检查 |
| 悬停展开后马上自己收回 | `mouseExited` 在面板改尺寸时被误触发 | 先判 `NSPointInRect(p, self.bounds)` 再收卡 |
| 悬停详情压到卡片边框 | `cells:` 的数量比实际塞进去的少 | 改单元格数时同步 `hoverExtraForCard:cells:` |
| 菜单栏图标是黑白方块 | 图片被当成 template | 确认 `image.template = NO` |
| 图标发虚 | 位图没按屏幕倍数出 | 用 backingScaleFactor 建 bitmap rep |
| 进程 CPU 占比一直是 0 | 进程列表每 3 tick 才扫一次，首轮没有基准 | 等 3–6 秒 |
| 液柱和数字对不上 | 液柱与文字取了不同的量 | 见第三·五节 |
| 数字贴住胶囊 / 间距忽宽忽窄 | 图标盒宽用了 `ringSize` 而不是 `pillW` | 画胶囊时传 `pillW` 宽的盒子 |
| CPU 频率恒为 0 | 频率表没读到或状态数对不上 | `MG_DEBUG_FREQ=1` 看表发现过程 |
| 频率偏低很多 | 混进了 `Core Performance Level` 通道 | 按子组 `Voltage States` 过滤 |
| 延迟恒为 — | ICMP 回包没跳过 IP 头 | 见第三·六节 |
| 磁盘写入恒为 0 | 键名是 `Bytes (Write)` 不是 `Bytes (Written)` | 已修 |
| CPU 频率恒为 0 | 频率表没读到或状态数对不上 | `MG_DEBUG_FREQ=1` 看表发现过程 |
| 频率偏低很多 | 混进了 `Core Performance Level` 通道 | 按子组 `Voltage States` 过滤 |
| 延迟恒为 — | ICMP 回包没跳过 IP 头 | 见第三·六节 |
| 磁盘写入恒为 0 | 键名是 `Bytes (Write)` 不是 `Bytes (Written)` | 已修 |
