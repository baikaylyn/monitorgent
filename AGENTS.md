# AGENTS.md · MonitorGent

> 给所有 AI 编程工具的交接说明。**开工前先读本文件，收工后更新「最近变更」。本目录未纳入 git。**
> 更新时间：2026-11-22

## 定位

把 AlDente 式的电池监测与 iStat Menus 式的整机监视合并成一个菜单栏常驻应用。
**外观可配**：右键菜单 → 外观（跟随系统 / 浅色 / 深色）与面板风格（玻璃 / 实心），持久化到 UserDefaults。

面板分五页：**概览**（整机功率与 SoC 分解、六路温度、CPU 集群频率与每核、GPU）、**内存**（压力/占用双环、分段构成、分页、进程排行）、
**电池**（电量/健康双环、充电功率与高负载应用、容量三项、循环条、电气六项、适配器四项）、**I/O**（网络与磁盘速率、本地/公网 IP、延迟、系统盘容量）、**传感器**（七组温度 min/avg/max、系统信息）。

菜单栏：左侧固定是**内存压力胶囊**（竖向圆角胶囊 + 底部向上填充的液柱，液柱高度跟当前显示的内存指标，颜色跟压力等级 绿 #34C759 / 黄 #FFCC00 / 红 #FF3B30，与活动监视器同色），
右侧文字可选 内存占用 % / 内存压力 % / 整机功率 / CPU 温度 / 仅图标。

只读采集，不做充电限流——Aldente 的「限充」能力不在本项目范围内。

## 技术栈

- Objective-C + ARC，`clang` 直接编译，无第三方依赖
- Cocoa（菜单栏 + NSPopover 自绘面板）、IOKit、CoreFoundation、QuartzCore
- `LSUIElement=true`，不占 Dock

## 数据来源（已在本机 M4 实测验证）

| 指标 | 来源 | 备注 |
|---|---|---|
| 整机输入功率 | SMC `PDTR`（W） | **首选，实时**。实测 `PDTR == VD0R × ID0R`（误差 < 0.05 W） |
| 适配器电压 / 电流 | SMC `VD0R` / `ID0R` | 实时。面板顶部那行「适配器 19.8 V · 0.88 A」就是它俩 |
| 系统侧功耗 | 输入 − 充入电池 | 不充不放时等于输入；**不要**用 `PSTR`，见下 |
| ~~遥测功率~~ | `PowerTelemetryData.*` / `BatteryData.AdapterPower` | ⚠️ **会冻住**：实测 `SystemPowerIn`/`SystemLoad`/`SystemVoltageIn`/`SystemCurrentIn` 连续几十秒一字不变，只能兜底 |
| SoC 功率分解 | IOReport `Energy Model`，dlopen `/usr/lib/libIOReport.dylib` | 单位 mJ/uJ/nJ 混用，必须按真实 elapsed 秒换算 |
| CPU / GPU / 电池 / SSD 温度 | AppleSMC，`Tp*` `Te*` `Tg*` `TB*` `TH*` `Tm*` `TW*` | 同前缀取最大；键名随芯片变化 |
| CPU 每核 / 用户 / 系统 | `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` 逐核 tick 差值 | 用完必须 `vm_deallocate` |
| GPU 利用率 | `IOAccelerator` 节点属性 `PerformanceStatistics.Device Utilization %` | 取多个加速器中的最大值 |
| 内存压力 | `kern.memorystatus_vm_pressure_level` + `host_statistics64` | 等级 1/2/4；面板环用 (wired+compressed)/total |
| 电池健康 / 循环 / 容量 | `AppleSmartBattery` 属性 | `Temperature` 单位 0.1K，需 `/10-273.15` |
| 分页 | `vm_statistics64` 的 pageins / pageouts 差值 | |
| 网络速率 | `getifaddrs` 累计字节差值，跳过 lo0 | 需要自己存上一帧做差 |
| 磁盘速率 | `IOBlockStorageDriver` → `Statistics.Bytes (Read)/(Written)` 差值 | |
| 进程内存 / CPU | `proc_listallpids` + `proc_pid_rusage(RUSAGE_INFO_V2)`：`ri_phys_footprint`、`ri_user_time+ri_system_time` 差值 | CPU 占比需两次全量扫描（每 3 个 tick 一次）才有值；拉不到其他用户的进程（WindowServer 等）属正常 |
| 系统盘容量 | `NSFileManager attributesOfFileSystemForPath:@"/"` | |
| 电池序列号 / 标称容量 / 适配器额定 | `AppleSmartBattery` 的 `Serial`、`NominalChargeCapacity`、`AdapterDetails.Watts` | 这三项是静态值，遥测冻住不影响 |
| 功率分流（概览页） | 输入 = SMC `PDTR`；分支 = IOReport 的 CPU/GPU/ANE/DRAM + 「其他」= 输入 − SoC | 「其他」是残差（屏幕/SSD/风扇/转换损耗），保证各分支相加等于顶部大字 |
| 低电量模式 | `NSProcessInfo.isLowPowerModeEnabled` | |
| 高负载应用 | `proc_pid_rusage` 的 user+system 时间差分 | **不是**真实能耗：per-process energy 需要 root 跑 powermetrics，文案标为「高负载应用」 |
| 开机时长 / 负载 | `NSProcessInfo.systemUptime`、`getloadavg` | |
| 温度分组统计 | 复用 SMC 温度键，按组算 min/avg/max | 「传感器」页用 |
| CPU 集群频率 | IOReport `CPU Stats` / `CPU Complex Voltage States` 的驻留差分 × `voltage-states*-sram` 频率表 | 无 sysctl 暴露；表在**设备树平面**（pmgr 节点），不是 IOService 平面 |
| GPU 核心数 / 显存 | `IOAccelerator` 的 `gpu-core-count`、`PerformanceStatistics.In use/Alloc system memory` | 无当前 GPU 频率与真实 FPS |
| 显示刷新率 | `CGDisplayCopyDisplayMode(CGMainDisplayID())` 的 `CGDisplayModeGetRefreshRate` | `NSScreen.maximumFramesPerSecond` 在无窗口进程返回 0，多屏时 mainScreen 也不稳 |
| 延迟 | 自建 ICMP Echo：`SOCK_DGRAM` + `IPPROTO_ICMP`，**无需 root** | 回包**带 IP 头**（首字节 0x45），必须按 IHL 跳过 |
| 公网 IP | HTTPS 查 `ipinfo.io/ip` → `ifconfig.me/ip` → `ddns.oray.com/checkip` → `api.ipify.org`，结果落盘缓存 10 分钟 | 唯一的外网请求；URL 顺序按国内可达性排 |

## 目录

| 路径 | 内容 |
|---|---|
| `src/MGSMC.*` | AppleSMC 读写封装（80 字节结构体、按类型解码） |
| `src/MGEnergy.*` | IOReport 订阅与能量增量 → 瓦数 |
| `src/MGSampler.*` | 汇总采集，串行队列 + dispatch timer，主线程回调 |
| `src/MGPanelView.*` | 面板全部绘制（五页、卡片、圆环、柱状、迷你图、页签命中） |
| `src/MGStatusIcon.*` | 菜单栏压力胶囊图标 + 温度计图标的绘制（彩色、非 template） |
| `src/MGFreqProbe.*` | CPU 集群频率（IOReport DVFS 驻留 × 设备树频率表） |
| `src/MGNetProbe.*` | ICMP 延迟 + 公网/本地 IP |
| `src/MGAppDelegate.*` | 菜单栏、popover、右键菜单、开机自启、进程图标补全 |
| `src/MGSelfTest.*` | 命令行自检 + 面板离屏渲染 |
| `tools/make-icon.py` | 图标生成（Pillow） |
| `build.sh` / `make-dmg.sh` | 构建 / 打包 |

## 常用命令

```bash
./build.sh                                      # 编译 + 组装 bundle
./build.sh --selftest                           # 编译后跑自检，打印全部指标
./build/MonitorGent --selftest                  # 只跑自检
./build/MonitorGent --watch 12                  # 连续采样，每帧一行：核对「数据是不是实时的」
./build/MonitorGent --hover-selftest            # 卡片悬停展开的自检（高度变化 / 误退出 / 页签不展开）
./build/MonitorGent --render-panel a.png 1      # 离屏渲染指定页（0 概览/1 内存/2 电池/3 I/O/4 传感器）
MG_HOVER_CARD=ov.power ./build/MonitorGent --render-panel a.png 0   # 渲染悬停展开态
./build/MonitorGent --render-panel-light a.png 0
./build/MonitorGent --render-icons icons.png    # 三档压力胶囊对照图（绿/黄/红）
./build/MonitorGent --render-status bar.png      # 菜单栏组合图（首页胶囊+数字｜温度计+温度，深/浅两行）
MG_DEBUG_FREQ=1 ./build/MonitorGent --selftest   # 打印 DVFS 表发现过程
./make-dmg.sh                                   # 打 DMG
MG_DEBUG_POPOVER=1 ./MonitorGent.app/Contents/MacOS/MonitorGent   # 启动即弹面板，便于截图
```

**改采集逻辑后先跑 `--selftest`**，改绘制逻辑后先跑 `--render-panel` 看排版，别靠点菜单栏盲猜。

## 注意事项

- 面板高度是「先算后画」：每张卡的高度在块首由常量算出，`MGDrawCard` 必须画在内容之前，
  否则卡片底色会盖住文字。改间距时高度常量要和 `cy +=` 序列一起改。
- 面板自己铺不透明底色（`MGPanelBase`），**不用** `NSColor.secondaryLabelColor` / `tertiaryLabelColor`：
  NSPopover 的 vibrancy 会改写这些语义色的解析结果，真机比预览暗一档。文字统一走 `MGSecondary()` / `MGTertiary()`。
- 切页会改变面板高度，必须经 `onLayoutChanged` 让宿主重设 popover `contentSize`；
  显示面板前也要先 `resizePanelToFit`，否则首帧按旧尺寸裁掉底部。
- 温度/内存/电池指标读不到时应显示「—」并隐藏整行/整卡，不要显示 0。
- **功率不要信 `PowerTelemetryData`**：在 macOS 26 / M4 上这组值会冻住几十秒
  （`SystemPowerIn`、`SystemLoad`、`SystemVoltageIn`、`SystemCurrentIn` 一字不变，
  `BatteryData.AdapterPower` / `SystemPower` 一起冻）。实时来源只有 SMC：
  `PDTR`（适配器输入，== `VD0R × ID0R`）、`VD0R`、`ID0R`。
- `PSTR` 不是「系统侧功耗」，而是**上一个采样周期的适配器输入回声**（实测与 1 秒前的 `PDTR`
  一位不差），只能当兜底。系统侧功耗用「输入 − 充入电池」算。
- 怀疑某个数是死的，就跑 `--watch 12`：每一列都该在两帧之间变化，连续多帧完全一样就要查取数来源。
- 菜单栏图标的**液柱高度必须和右侧数字说的是同一件事**：数字选「内存压力 %」时液柱用压力比，
  否则用占用率。曾经出现「环 40% / 数字 80%」的错位，很难被用户理解。
- 菜单栏图标必须 `isTemplate = NO` 并自己按 backingScaleFactor 出位图，否则被菜单栏染成单色或发虚。
- 压力三色**写死 sRGB**（#34C759 / #FFCC00 / #FF3B30 = 苹果原生 systemGreen/Yellow/Red）。
  离屏位图上下文没有 appearance，取 `NSColor.systemGreenColor` 之类的动态色可能解析成 dark 变体，
  和活动监视器对不上——「颜色要做对」这条是用户明确提过的要求。
- 进程列表每 3 个 tick 全量扫一次，进程图标只在主线程补（AppKit 不能在采样线程碰）。
- 菜单栏被 Ice 之类的工具收纳时，新应用默认可能落在折叠区，属正常现象。
- 动效由 **CADisplayLink** 驱动（跟屏幕刷新同步，NSTimer 会抖），`easedSnapshot` 把数值插值后交给绘制。
  `setAnimating:` 必须在面板关闭时关掉，否则后台空转。
- **性能红线**：颜色 / 字体 / 渐变 / 属性串全部缓存（`MG_CACHED_COLOR`、`MGGradient`、`MGDrawText` 内建缓存）。
  这些对象每帧被调用几十次，不缓存就会明显掉帧。改绘制代码时不要临时 new NSColor/NSGradient。
- 玻璃风格靠 NSPopover 自带材质，面板只压 2% 色 + 斜向反光 + 跟随鼠标的径向高光（液态玻璃感）。
  离屏预览没有真实毛玻璃，所以 `--render-panel` 用 `glassEnabled = NO` 的实心观感出图。
- 未签名的包只能本机自用；分发需开发者证书与公证。

## 卡片悬停展开（v0.9.2）

鼠标停在哪张卡上，那张卡就**向下长出 2~3 行详情**，同时套一圈本色描边——照着 Stats / iStat 的交互做的。

- 每张卡在块首用 `hoverExtraForCard:key cells:N` 算附加高度（`N` 必须等于实际塞进
  `drawDetailCells:` 的单元格数，2 个一行；`cells:4` 只加两行，写错就会把最后一行压到卡片边框上）。
  绘制端用 `bottom:` 定位，内部自己按行数往上推，别再手算 `cardH - N * 行高`。
- `registerCard:rect:tint:` 每帧登记矩形，`mouseMoved` 拿它做命中；切页要清空这张表。
- **高度是瞬时变的，只有内容做淡入**（0.12s）。别把高度也做成逐帧动画：
  `onLayoutChanged` 会重设 `popover.contentSize`，逐帧调会让面板持续抖动。
- `mouseExited` 里要判断 `NSPointInRect(p, self.bounds)` 再决定是否收卡：
  面板因展开而改尺寸时，AppKit 会在光标其实还在视图内的情况下补发 `mouseExited`，
  无脑清悬停会出现「展开一下又自己收回去」。
- 详情值走 10.5pt 等宽、右对齐，标签固定占 62pt；长文本靠截断而不是压到标签上。
  两列里塞不下「进程名 + 数值」时只留数值（名字在上面的榜单里）。
- 自检：`./build/MonitorGent --hover-selftest`（模拟进入/换卡/视图内退出/真退出/页签不展开）；
  出图：`MG_HOVER_CARD=ov.power ./build/MonitorGent --render-panel a.png 0`。
- 现有卡片键：`ov.power` `ov.temp` `ov.cpu` `ov.gpu` / `mem.main` `mem.procs` /
  `bat.rings` `bat.power` `bat.cap` `bat.elec` `bat.adapter` / `io.net` `io.disk` / `sen.temp`。

## 当前状态（2026-11-26）

- 源码与 `/Applications/MonitorGent.app` 已是 **0.9.7（build 21）**，签名 `AgentDeck Local Signing` 有效、单实例运行
- 0.9.6 去掉趋势图里自走的流光带与扫描线；0.9.7 再去掉末端的雷达波扩散与光斑呼吸，图表彻底静止（离屏两相位 0 差异）
- `MGPanelView.m` 3,460 → **803**：五页拆成 `MGPanelView+{Overview,Memory,Battery,IO,Sensors}.m`，绘制与配色进 `MGDraw.m` / `MGTheme.m`，ivar 进 `MGPanelViewInternal.h`
- 回归：`./verify.sh`（10 张 golden 逐像素 + 签名）与 `--selftest` 均绿
- 0.9.3 备份在 `_backup/MonitorGent-0.9.3-20261126.app`；DMG 已补齐 **0.9.7**（`build/MonitorGent-0.9.7.dmg`，728 K，11-26 20:52，`hdiutil verify` CRC32 `$625A55A0` VALID，卷内 0.9.7/build 21、签名 PASS）
- 未完成：真实交互（切页 / 悬停 / 右键菜单）人工点验（DMG 已在 11-26 20:52 补齐到 0.9.7）

## 最近变更

- 2026-11-26 v0.9.5：去掉 `MGDrawLiquidGlass` 第 ④ 段「缓慢横移的流光带」（`_pulse` 驱动的斜向扫光），玻璃不再自走；fixture 连拍两次 0 像素差为证。v0.9.4：面板拆分后首次装机（0.9.3 → 0.9.4）。

- 2026-11-23 v0.9.2：**卡片悬停展开详情**（鼠标停在哪张卡就长出一圈描边 + 2~3 行专项数据，覆盖概览/内存/电池/I-O/传感器共 14 张卡）；新增 `--hover-selftest`；修 `mouseExited` 误收卡与「重开面板残留展开」两处；网络延迟的前两次 ping 不再计入丢包（避免刚打开就报 100% 丢包）
- 2026-11-23 v0.9.1：**修功率数据不及时**（遥测 `PowerTelemetryData` 会冻住几十秒 → 改用 SMC `PDTR`/`VD0R`/`ID0R`；`PSTR` 实为 1 秒前的输入回声，降级为兜底）；概览页新增**功率分流桑基图**（输入 → CPU/GPU/ANE/DRAM/其他/电池，分支相加等于顶部大字）；新增 `--watch N` 实时性核对工具
- 2026-11-23 v0.9：菜单栏压力**圆环 → 竖排胶囊液柱**（`MGDrawGaugePill`：白/深灰描边胶囊、内部不铺底、压力色从底部填充，宽高比 0.46 对齐参考图）；压力色改按苹果原生三色写死 sRGB 并加注释说明为何不取动态系统色；修正胶囊与右侧数字的间距（图标盒宽必须用 pillW 而不是 ringSize）
- 2026-11-23 v0.8：温度计菜单栏图标（分温度 / SoC 四档颜色，空心玻璃管 + 分色液柱）、副读数菜单（默认电池温度）、七层液态玻璃面板；修复离屏渲染两处（不透明渐变铺底、按 panel appearance 解析动态颜色）
- 2026-11-22 v0.5：温度改显示分组平均值（原峰值会因单核睿频乱跳）；电池页补齐 AlDente 式详情（充电功率/容量三项/循环条/电气/适配器/序列号/低电量模式）；外观与面板风格可配；CADisplayLink + 全量对象缓存（实测 0 掉帧）；玻璃风格与鼠标跟随高光
- 2026-11-22 v0.4：CPU 集群频率（IOReport DVFS 实测满载 4.4 GHz）、GPU 卡（核心数/显存/刷新率）、ICMP 延迟与公网 IP、动效层（数值缓动/环形扫入/淡入位移/悬停/呼吸点）、趋势线平滑、浅色改白卡浅灰底
- 2026-11-22 v0.3：菜单栏改为内存压力环（弧长随指标、颜色随压力等级）；新增「传感器」页（七组温度 min/avg/max + 系统信息）、I/O 页系统盘容量、进程 CPU 占比
- 2026-11-22 v0.2：四页签面板；内存/电池环形仪表；CPU 每核堆叠柱；进程内存排行；网络与磁盘速率；GPU 利用率；自绘面板底色修对比度
- 2026-11-22 v0.1：建立项目，功率/温度/内存/电池四卡，自检与离屏渲染工具
