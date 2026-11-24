# MonitorGent

macOS 菜单栏硬件监测：整机功率、SoC 分解、温度、内存压力、电池健康、I/O。Objective-C，无第三方依赖。

```bash
./build.sh     # 编译 MonitorGent
./make-dmg.sh  # 打包 DMG
```

- 系统要求：macOS 13+（面向 Apple Silicon）
- 源码：`src/`
- 数据全部来自本机 IOKit / sysctl / SMC，不联网

> 本项目文档已冻结：进度、构建与踩坑以 `~/Desktop/0-全项目进度与构建汇总.md` 为准。
> 公开产品页：<https://github.com/baikaylyn/monitorgent-showcase>
