<div align="center">

<img src="Resources/AppIcon-1024.png" width="160" alt="DockBar"/>

# DockBar

> 在 Touch Bar 上放一套 Dock，并保留右侧系统控制条

[![Version](https://img.shields.io/github/v/tag/yanghuanrong/DockBar?label=version)](https://github.com/yanghuanrong/DockBar/releases)
[![DMG 体积](https://img.shields.io/badge/DMG%E4%BD%93%E7%A7%AF-739KB-blue)](https://github.com/yanghuanrong/DockBar/releases/latest)
[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey)](https://github.com/yanghuanrong/DockBar)
[![Downloads](https://img.shields.io/github/downloads/yanghuanrong/DockBar/total?label=downloads)](https://github.com/yanghuanrong/DockBar/releases)

原生 Swift · 仅 Apple Silicon · 点击菜单栏图标打开设置

</div>

---

## 功能

- 触控栏显示固定应用、正在运行的应用和废纸篓
- 点击切换应用；长按可隐藏、退出
- 左侧 Magpie 额度环（已用百分比），顺序可在设置里调整
- 左侧可选「正在播放」音乐组件：封面 + 歌名/歌手 + ⏮ ⏯ ⏭，支持任意播放器（网易云、QQ音乐、Spotify、浏览器等）
- 设置分「通用 / 布局 / 额度」：拖动分隔条改额度宽度，Dock 吃满剩余空间；组件可自由排序，每个组件可选放 Dock 左侧或右侧（系统控制条前）
- 系统控制条留在右侧

## 安装指南

### 通过 Homebrew 安装

```bash
brew tap yanghuanrong/tap
brew install --cask dockbar
```

更新：

```bash
brew update && brew upgrade --cask dockbar
```

### 下载安装

1. 从 [Release](https://github.com/yanghuanrong/DockBar/releases/latest) 下载 `DockBar-x.y.z.dmg`
2. 把 DockBar 拖入 Applications 文件夹

### 首次打开

未公证。若系统提示无法验证开发者：右键 DockBar → 打开，或：

```bash
sudo xattr -d com.apple.quarantine /Applications/DockBar.app
```

然后到「系统设置 → 隐私与安全性 → 辅助功能」勾选 DockBar。触控栏显示请选「App 控制」或「展开的控制条」，否则系统功能键会挡住 Dock。

额度数据来自本机 Magpie（`127.0.0.1:3425`）。没有 Magpie 时，Dock 仍可用。

「正在播放」音乐组件默认关闭，在「设置 → 布局 → 左侧组件」里打开。它基于开源的
[mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)（BSD-3，随 App 打包）读取系统 Now Playing 信息，
因此能识别任意播放器；封面与控制按钮同样来自系统播放状态。若未来 macOS 收紧该通道，组件会显示「未在播放」，不影响 Dock 其它功能。

### 从源码构建

```bash
git clone https://github.com/yanghuanrong/DockBar.git
cd DockBar
./scripts/build.sh
open build/DockBar.app
```

需要 macOS 13+ 与 Xcode Command Line Tools。打开发版 DMG：`./scripts/build.sh dmg`。
