# 苹果日历时间管理

原生 macOS 菜单栏 App，支持番茄倒计时、正计时、暂停继续、自定义分类，以及计划时段与实际用时对照。完成计时后可以填写执行心得，按日、周、月生成 Markdown 复盘。

## 下载和安装

适用 macOS 14 或更新版本，支持 Apple 芯片和 Intel Mac。在 GitHub Releases 的 Assets 中下载 macOS 测试 ZIP，解压后将「苹果日历时间管理.app」拖进「应用程序」。使用预编译 App 无须安装 Xcode。

当前测试 ZIP 使用临时签名，尚未经过 Apple 公证。通过网络下载时，macOS Gatekeeper 可能拦截运行。可在本机从源码构建试用。

## 使用

- 在「今日」新建计划时段，点 ▶ 按计划开始计时。在「今日安排与提醒」可从苹果提醒事项开始计时。
- 在「设置」中按需连接苹果日历、提醒事项和系统通知。选择苹果日历同步账户后，计时记录会写入按分类创建的日历。
- 结束后点「写执行心得」，或从实际时间轴点铅笔补写。可以记录完成的事、卡住的原因，以及下次的调整。心得保存在本地记录和导出的 Markdown 中。
- 在「设置 → 自动复盘 → 复盘保存文件夹」选择位置。默认目录为 `~/Library/Application Support/CalendarTime/复盘`。选择已有的 Obsidian 库内目录时，可以在 Obsidian 中打开复盘。普通文件夹可以配合任意 Markdown 编辑器使用。
- 更改目录后，新生成和自动更新的复盘使用所选目录，旧文件留在原处。日、周、月按北京时间统计。

## 从源码构建

需要提供 macOS SDK 的 Xcode 或 Command Line Tools。在项目根目录构建通用版本，或者按本机架构安装到 `~/Applications`。

```sh
./构建.sh
./安装.sh
```

默认构建产物位于 `build/苹果日历时间管理.app`。对外分发时，用 Developer ID Application 签名并通过 Apple 公证，然后把 App 压缩成 ZIP，作为 GitHub Release 的附件发布。签名证书可通过环境变量 `CALENDAR_TIME_SIGN_IDENTITY` 传入构建脚本。

- [Apple Developer ID 签名](https://developer.apple.com/developer-id/)
- [GitHub Releases 说明](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases)
