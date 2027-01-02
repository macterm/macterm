<p align="center">
  <img src="../icon.png" width="80" alt="" />
</p>

<h1 align="center">Macterm v2 的新功能</h1>

<p align="center">
  自版本 1 以来的新功能和变更。
</p>

## 嵌套项目

项目可以包含标签页和其他项目。

<video src="../clips/01-nested-projects.mp4" autoplay loop></video>

## Markdown 窗格

Markdown 文件会在终端旁边打开。

<video src="../clips/03-markdown-pane.mp4" autoplay loop></video>

## 标签页预览

将指针停在边栏中的标签页上，即可查看其内容。

<video src="../clips/06-tab-previews.mp4" autoplay loop></video>

## 捏合放大

在触控板上张开双指，即可放大窗格的画面。

<video src="../clips/07-pinch-zoom.mp4" autoplay loop></video>

## 项目卡片

可以在项目屏幕中添加和排列卡片。

<video src="../clips/08-project-cards.mp4" autoplay loop></video>

## 远程项目

远程主机无需设置，只需登录一次。

<video src="../clips/02-remote-host.mp4" autoplay loop></video>

## 项目洞察

项目洞察显示你在项目中停下的位置。它使用 Mac 上的 Apple 智能，因此仅在支持 Apple 智能的 Mac 上可用。

<video src="../clips/04-project-insights.mp4" autoplay loop></video>

## 程序状态

标签页会显示其程序的状态。

<video src="../clips/05-program-status.mp4" autoplay loop></video>

## MCP 服务器

编码代理可以通过 Macterm 的 [MCP 服务器](https://macterm.thdxg.dev/docs/cli#mcp-server)使用你的标签页和窗格。

## 更多功能

- 可以在设置中更改终端的主题、字体和窗口内边距。
- 在设置中按 ⌘F 可以查找设置项。
- 上下文菜单会显示每个操作的快捷键。
- 新增了 GitHub 和 Tailscale 扩展。
- 可以为程序坞图标选择颜色主题。
- 用“自定义”将 Git 扩展的 Status 卡片添加到项目屏幕，即可查看分支和已更改的文件。

## 更改

- 你的窗口和标签页已在相同的文件夹中重新打开。
- 在本地窗格中运行的程序会在更新后继续运行。在提示符处等待的窗格会启动新的 shell。
- MCP 服务器取代了面向编码代理的 Macterm 技能。
- 运行时间不足 5 秒的命令结束时不会发送通知。
- 窗格保留更多回滚内容，最多 500 MB。
- 脚本中用 `macterm api call` 代替控制套接字。
- 选中的文本默认不再复制到剪贴板。要在每次选中时复制，请在设置 → 通用中打开**选中时复制**。
- 设置中的后台 SSH 开关和标签页状态开关已移除。
