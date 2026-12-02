# DockBar

在带 Touch Bar 的 MacBook 上，把 Dock 和 Magpie 额度放进触控栏，并保留右侧系统控制条。

![DockBar](Resources/AppIcon-1024.png)

## 功能

- 触控栏显示固定应用、正在运行的应用和废纸篓
- 点击切换应用；长按可隐藏、退出
- 左侧 Magpie 额度环（已用百分比），顺序可在设置里调整
- 设置分「通用 / 布局 / 额度」：拖动分隔条改额度宽度，Dock 吃满剩余空间
- 点击菜单栏图标打开设置

## 构建

需要 macOS 13 及以上、Apple Silicon。

```bash
./scripts/build.sh
open build/DockBar.app
```

安装到 `/Applications` 后，到「系统设置 → 隐私与安全性 → 辅助功能」勾选 DockBar。触控栏显示请选「App 控制」或「展开的控制条」，否则系统功能键会挡住 Dock。

额度数据来自本机 Magpie（`127.0.0.1:3425`）。没有 Magpie 时，Dock 仍可用。
