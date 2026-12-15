# MonitorGent 功能导览片（tour）

3 分 55.5 秒（235.5 s）的**界面 / 功能导览视频**，与 60 秒宣传片定位不同：宣传片造氛围，导览片把每个界面分区讲清楚。

- 成片：`MonitorGent-tour-1080p.mp4`（1920×1080 / 60 fps / H.264 + AAC）
- 分享版：`MonitorGent-tour-720p30.mp4`（1280×720 / 30 fps）
- 风格：动画式导览——面板打开 → 镜头推近到某个分区 → 右侧文字解释 → 移到下一个分区；深色面板；轻配乐 + 画面内字幕（无旁白）

## 素材口径：界面 100% 是真的

所有面板、菜单栏状态项、异常弹窗都由 **MonitorGent 自己的绘制代码离屏渲染**，不是 HTML 复刻，也不截图：

| 素材 | 来源 | 倍率 |
|---|---|---|
| `assets/panels/p0..p5.png` | `--render-fixture <png> <page>`（固定 fixture，基准日 2026-12-09 23:00） | 3x |
| `assets/states/*.png`（31 个状态） | 同一入口 + 环境变量：悬停展开 / 历史三档 / 对比上周 / 曲线 hover / 热力柱 hover / 后台异常命中 / 玻璃材质 / 关掉电池页的五页签 | 3x |
| `assets/menu/status_b*_ring*.png` | `--render-status-one <png> <scale> <dark> <badge> <ring>`（补丁新增） | 8x |
| `assets/menu/toast_dark_3x.png` | `--render-toast` | 3x |
| `assets/menu/{status_pill,status_ring,toast_dark,icons_pill}.png` | 原生 1x 入口，留档用，不进成片 | 1x |
| `assets/cards/*.json` | `MG_DUMP_CARDS`（补丁新增，KVC 导出 `_cardRects`） | — |
| `assets/manifest.js` | 由上面的 PNG 尺寸与卡片矩形自动生成（`w/h` 折算回 pt） | — |

固定 fixture 保证每次重出片数据一致，不会「今天明天两个样」。

### 版本

- 渲染器与素材基于仓库 **HEAD = `f80bf2c` / tag v0.22.0**，本机 `/Applications/MonitorGent.app` 也是 **0.22.0（build 42）**，两者一致。
- 片中覆盖了 0.21.0 / 0.22.0 的新内容：
  - 「用不上的页可以关掉」（0.22.0，素材 `states/p0_5tabs.png`，`MG_FIXTURE_HIDDEN=2`）
  - 后台异常判据（0.21.0：低于 1 W 不判、告警级必须有热量证据）
- 面板页脚版本号由 App 自己画，所以素材里显示的就是 v0.22.0。

## 分镜表（35 镜 / 8 章）

| 起 | 止 | 章节 | 标题 |
|---|---|---|---|
| 0.0 | 4.5 | — | 开场标题卡「MonitorGent 功能导览 · v0.22.0」 |
| 4.5 | 10.5 | 01 菜单栏 | 菜单栏常驻 |
| 10.5 | 16.5 | 01 菜单栏 | 两种标记画法（胶囊 / 圆环） |
| 16.5 | 23.0 | 01 菜单栏 | 红点与黄点 |
| 23.0 | 29.5 | 01 菜单栏 | 右键菜单能改什么 |
| 29.5 | 33.5 | 02 概览 | 点开就是完整面板（自上而下摇镜） |
| 33.5 | 40.5 | 02 概览 | 用不上的页可以关掉（六页签 → 五页签） |
| 40.5 | 47.5 | 02 概览 | 整机功率 |
| 47.5 | 54.5 | 02 概览 | 停在卡片上会展开详情 |
| 54.5 | 61.0 | 02 概览 | 温度 |
| 61.0 | 67.5 | 02 概览 | CPU |
| 67.5 | 73.0 | 02 概览 | GPU |
| 73.0 | 79.5 | 02 概览 | 谁在吃 CPU |
| 79.5 | 86.0 | 02 概览 | 更新 |
| 86.0 | 93.5 | 03 内存 | 压力与已用 |
| 93.5 | 100.0 | 03 内存 | 四段构成 |
| 100.0 | 106.5 | 03 内存 | 内存占用排行 |
| 106.5 | 113.0 | 04 电池 | 电量与健康度 |
| 113.0 | 119.5 | 04 电池 | 充电功率 |
| 119.5 | 127.0 | 04 电池 | 容量与循环 |
| 127.0 | 133.0 | 04 电池 | 电芯与适配器 |
| 133.0 | 140.5 | 05 I/O | 网络 |
| 140.5 | 147.5 | 05 I/O | 磁盘与存储 |
| 147.5 | 154.5 | 06 传感器 | 温度传感器 |
| 154.5 | 161.5 | 06 传感器 | 逐点温度与系统信息 |
| 161.5 | 169.5 | 07 历史 | 三档回看与对比上周 |
| 169.5 | 176.5 | 07 历史 | 今日小结 |
| 176.5 | 185.0 | 07 历史 | 后台异常（含 0.21 判据） |
| 185.0 | 192.0 | 07 历史 | 降频判断 |
| 192.0 | 200.5 | 07 历史 | 六张曲线（hover 读数） |
| 200.5 | 207.5 | 07 历史 | 最近告警 |
| 207.5 | 215.5 | 07 历史 | 近 7 天与电池长期 |
| 215.5 | 223.0 | 08 后台异常 | 弹窗型警告 |
| 223.0 | 229.0 | 08 后台异常 | 三级反应 |
| 229.0 | 235.5 | — | 结尾标题卡 |

文案全部取自项目 README / CHANGELOG / 源码，不编造功能点。

## 目录

```
tour/
├─ index-tour.html        分镜本体（window.__seek / __duration / __ready 契约）
├─ make_score.py          numpy 合成配乐（235.5 s，A 小调四和弦循环 + 章节钟声）
├─ build-tour.sh          一键出片：配乐 → 抓帧 → 编码 → 混音 → 720p 分享版
├─ capture.mjs            Edge 无头 + CDP 逐帧抓图
├─ encode.m / mux.m / sheet.m / dumpframe.m   AVFoundation 编码 / 混音 / 联系表
└─ tools/
   ├─ build-renderer.sh   从 HEAD 快照 + 补丁编译高倍率渲染器到 /tmp/mg-render
   ├─ patch_renderer.py   渲染器补丁（不改仓库）
   └─ render-assets.sh    重新生成 assets/ 全部素材与 manifest.js
```

## 重出

```zsh
cd ~/开发台/MonitorGent/tour

# 只改了分镜 / 文案（素材不变）——最常用
rm -f score.wav            # 分镜时长变了才需要；make_score.py 会校验时长与章节边界
./build-tour.sh            # 默认 60 fps，约 12 分钟

# 改了界面（需要新素材）
./tools/build-renderer.sh  # 默认 HEAD；可传 commit / tag
./tools/render-assets.sh
./build-tour.sh
```

环境变量：`FPS=30 ./build-tour.sh`（出 30 fps）、`BITRATE=8000000`。

依赖：macOS 自带 clang / AVFoundation、Node 22、Microsoft Edge、python3 + numpy + Pillow。**不需要 ffmpeg**。

> `make_score.py` 启动时会解析 `index-tour.html`，核对总时长与章节起点；不一致直接报错，避免配乐与画面错位。增删镜头后按报错提示同步 `DUR` / `CHORDS` / `TRANS`。

## 渲染器补丁（`tools/patch_renderer.py`）

只作用于 `/tmp` 里的快照副本，仓库零改动：

1. `MG_RENDER_SCALE=<n>` —— 面板 / 弹窗按 n 倍像素渲染（默认 1，走原有 1x 路径）。做法：离屏 `NSWindow` + 宿主视图 + `cacheDisplayInRect:toBitmapImageRep:`（rep 像素 = 点 × N，`rep.size` 写点值）。给 `NSImage` 追加高像素 representation 再 `lockFocusFlipped:` 是**无效**的，实测仍输出 1x。
2. `MG_DUMP_CARDS=<json>` —— 导出当前页每张卡片矩形（面板 pt 坐标），供镜头取景与高亮框定位。
3. `MG_RENDER_RANGE=<0|1|2>` / `MG_RENDER_COMPARE=<0|1>` —— 历史页三档与「对比上周」开关。
4. `--render-status-one <png> <scale> <dark> <badge> <ring>` —— 单条菜单栏状态项（原生 `--render-status` 是 1x 合成图，放大后糊）。

`MG_FIXTURE_HIDDEN`（0.22.0 自带）、`MG_HOVER_CARD`、`MG_RENDER_HOVER`、`MG_RENDER_HEAT`、`MG_RENDER_PROCWATCH`、`MG_RENDER_GLASS` 是仓库原有钩子，补丁不碰。

## 已知取舍

- 右侧文字栏是画面内字幕，不是可关闭的外挂字幕轨；如需 SRT 可从 `index-tour.html` 的 `S` 数组导出。
- 菜单栏单项为 8x 渲染、片中最大放到约 6x 显示；面板为 3x、镜头推近后接近 1:1。
- 片长按「每个功能都讲」定在 235.5 s，贴近 3–4 分钟区间的上沿。
