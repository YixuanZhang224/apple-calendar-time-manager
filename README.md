# 苹果日历时间管理 | Mac 规划与复盘

用苹果日历看日程，工作时用番茄钟，到了复盘还要找回那天做了什么。这个原生 macOS App 把规划、菜单栏计时和 Markdown 复盘放在一起。比如，先给「论文写作」排一个小时，开始工作时点一下 ▶，结束后就能对照原计划、实际用时和写下的心得。

[下载 Mac 版 1.4.3 测试包](https://github.com/YixuanZhang224/apple-calendar-time-manager/releases/download/v1.4.3-test.1/CalendarTime-macOS-1.4.3-universal-test.zip) · [查看发行说明](https://github.com/YixuanZhang224/apple-calendar-time-manager/releases/tag/v1.4.3-test.1)

## 一、核心功能

- **日、周和清单规划**。在时间网格拖出一个计划块，填写名称并选择分类。周视图可以跨天移动计划，拖动上下边缘可调整时长。
- **自定义日期和工作时段**。日期可键盘输入或从月历选择。日视图和周视图支持缩小显示范围，例如 09:00–22:00。
- **菜单栏计时**。支持正计时和番茄倒计时，可暂停、继续、结束或补记。菜单栏能看到正在做的事和计时时间。
- **对照计划与实际**。每条计划可以直接开始计时，复盘时可查看计划用时、实际记录和时段内的其他活动。
- **把心得写在对应的时段下**。在实际时间轴中直接填写或修改，导出的 Markdown 日、周、月复盘也会把心得放在对应记录下。

## 二、下载与安装

支持 **macOS 14 及以上**，同一个下载包适用于 Apple 芯片和 Intel Mac。

1. 在 [1.4.3 发行页](https://github.com/YixuanZhang224/apple-calendar-time-manager/releases/tag/v1.4.3-test.1) 的 **Assets** 里下载 `CalendarTime-macOS-1.4.3-universal-test.zip`。
2. 解压，打开「苹果日历时间管理.app」，也可把它拖进「应用程序」。使用预编译版本无需安装 Xcode。
3. 首次启动可选择连接苹果日历和提醒事项。macOS 会分别请求这两项权限。以后启动会使用系统已有的授权。

> 当前为临时签名的测试版，尚未通过 Apple 公证。macOS 可能拦截从网络下载的 App，也可能在升级后重新请求权限。可以按下文在本机从源码构建。 [Apple 的 macOS 分发说明](https://developer.apple.com/macos/distribution/)

## 三、快速上手

### 1. 先排出今天的计划

打开「规划」，切到日视图或周视图。可以在日期栏输入 `2026-12-03` 后按回车，也可以点月历图标。点网格右下角的「显示时段」，设置每天想看到的开始和结束时间，清单仍按天列出全天安排。

拖动时间网格的空白处可以带入起止时间。连接提醒事项后，也可以把侧栏中的到期或逾期提醒拖到网格，标题会自动带入，默认时长为 30 分钟。

### 2. 开始计时，记录实际做了什么

点计划块上的 **▶**，或在「今日」选择番茄倒计时或正计时。时间和当前事项会显示在 Mac 顶部菜单栏。结束后，可以点实际时间轴对应记录下方的「写心得」，记下完成的事、卡住的地方和下次的调整。

在「设置 → 苹果日历」中可以选择计时同步账户。获得日历权限后，App 可显示苹果日程，并把实际计时记录写进所选账户的分类日历。

### 3. 生成日、周、月复盘

到「复盘」选择周期，点「生成并打开复盘」。到「设置 → 自动复盘 → 复盘保存文件夹」可选择普通文件夹或 Obsidian 库内目录。

默认复盘路径是 `~/Library/Application Support/CalendarTime/复盘`。统计按北京时间计算，周一为一周的起点。

## 四、数据与权限

- 新安装的计时记录默认保存在本机的 `~/Library/Application Support/CalendarTime/计时记录.json`。
- 日历和提醒事项可以按需连接。同步到 iCloud 或共享日历的事件会遵循该日历账户的同步与共享设置。
- 执行心得默认保存在本机记录和 Markdown 复盘中。开启「将执行心得同步到日历备注」后，心得也会写入计时事件的备注，适用所选日历的共享权限。

## 五、从源码构建

需要安装带有 macOS SDK 的 Xcode 或 Command Line Tools。在仓库根目录运行：

```sh
./构建.sh   # 生成支持 Apple 芯片和 Intel 的 App
./安装.sh   # 构建本机架构的 App 并安装到 ~/Applications
```

默认构建产物位于 `build/苹果日历时间管理.app`。对外分发可通过环境变量 `CALENDAR_TIME_SIGN_IDENTITY` 指定 Developer ID Application 签名，再提交 Apple 公证。

## 六、反馈

遇到问题或想提建议，欢迎在 [Issues](https://github.com/YixuanZhang224/apple-calendar-time-manager/issues) 里说明 macOS 版本、App 版本和复现步骤。

README 的章节组织参考了 [cypanda/weekly-report](https://github.com/cypanda/weekly-report)。
