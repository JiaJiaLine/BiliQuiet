# BiliQuiet · B站小窗

基于 Swift、AppKit 和 WebKit 的非官方 macOS 播放器。小窗可以被其他窗口盖住。当前版本 1.1.7。

## 从源码构建

需要 Apple Silicon Mac、macOS 13 或更高版本，以及 Xcode Command Line Tools。

```sh
git clone https://github.com/JiaJiaLine/BiliQuiet.git
cd BiliQuiet
zsh src/build.sh
```

在访达中打开生成的 `build/B站小窗.app`。构建脚本使用本地临时签名。应用启动时不加载视频，粘贴 B站链接或 BV 号，点击「打开」。

## 使用

| 快捷键 | 操作 |
| --- | --- |
| ⌘1 | 网页模式，正常浏览和登录 |
| ⌘2 | 沉浸模式，移出鼠标后隐藏控件并继续播放 |
| ⌘3 | 摸鱼模式，移入显示并恢复播放，移出暂停并隐藏 |
| ⌘− | 缩小到 480 点宽 |
| ⌘L | 展开地址栏 |
| ⌘[ | 后退 |
| ⌘R / ⇧⌘R | 刷新 / 重建页面并清空本次浏览历史 |
| ⌘P | 播放或暂停 |
| ⌘W | 关闭并退出 |

摸鱼模式下，把鼠标移到视频底部可操作网页播放控件。找不到窗口时点击 Dock 图标，可返回网页模式并保持暂停。隐藏应用或最小化会释放页面。

## 实现与限制

- `src/main.swift` 管理窗口、导航和媒体暂停，`src/player.js` 适配网页播放器和弹幕布局。
- 应用使用 WebKit 默认网站数据存储，登录状态可能保留。运行日志位于 `~/Library/Logs/BiliQuiet/lifecycle.log`，包含操作事件和加载域名。
- 网站更新可能影响控件和弹幕显示。直播恢复时可能跳到当前进度。
