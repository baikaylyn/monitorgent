# 金标图说明（MonitorGent 重构安全网）

这些 PNG 是**重构前的正确渲染结果**，用于证明「拆分代码后界面一点没变」。

## 为什么需要 fixture

`--render-panel` 走的是**实时采样**（真实功率、温度、进程名），同一台机器连续两次渲染结果都不同，
无法当基线。因此新增了测试专用入口：

```
./build/MonitorGent --render-fixture       out.png [0..5]   深色
./build/MonitorGent --render-fixture-light out.png [0..5]   浅色
```

它用 `src/MGFixture.m` 里写死的一份 `MGSnapshot` + 固定历史曲线渲染，
**输出逐字节稳定**（2026-11-25 实测两次 SHA-256 相同），才具备可比性。

页码：0 概览 / 1 内存 / 2 电池 / 3 I/O / 4 传感器 / 5 历史。

## 什么时候可以更新金标

只有当**这次改动本来就要改外观**时才更新，并且要单独一个 commit，写清「预期内变化」：

```
./build.sh
for p in 0 1 2 3 4 5; do
  ./build/MonitorGent --render-fixture       tests/golden/panel-$p-dark.png  $p
  ./build/MonitorGent --render-fixture-light tests/golden/panel-$p-light.png $p
done
```

纯重构（拆文件、提函数、改导入）**绝不允许**更新金标——不一致就是搬错了。

## 覆盖范围

十二张图锁定了：配色与自适应深浅、字体与字号、圆角与卡片描边、液态玻璃、环/条/波形/徽章、
功率分流图、五行容量卡与悬停细则、进程榜行数与列宽、逐点温度行数、系统与适配器信息、
文案与单位、面板自然高度与裁切边界。改这些地方的代码，金标会立刻报警。

不覆盖：真实数据下的异常值（如 NaN 隐藏行）、悬停交互的中间态、菜单栏图标绘制。
