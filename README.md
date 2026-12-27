[English](README.en.md) | 简体中文

# NeatShot ✂️ — macOS 原生截图、录屏与标注工具

![Platform](https://img.shields.io/badge/platform-macOS%2014.0%2B-brightgreen)
![Arch](https://img.shields.io/badge/arch-Universal%20(Apple%20Silicon%20%26%20Intel)-blue)
![License](https://img.shields.io/badge/license-MIT-green)

基于 [WeChatShot](https://github.com/zwkere/WeChatShot) 优化，应用包名为 `com.lionheart.enshort`。

**NeatShot** 是一款使用原生 **Swift + AppKit + ScreenCaptureKit + Vision** 开发的轻量级 macOS 菜单栏工具，集截图与标注、滚动长截图、本地 OCR / 二维码识别、MP4 / GIF 录屏与视频编辑、操作教程录制、贴图与像素检查器、手机屏幕采集，以及内置 MCP 服务器与命令行工具于一体。

---

## 🚀 从源码快速开始（无需证书与账号）

### 环境要求

- **运行环境（最低系统版本）**：macOS 14.0 Sonoma 及以上（Universal：Apple Silicon & Intel）
- **编译工具链**：Xcode 26 / macOS 26 SDK（Swift 6.3，源码使用了 macOS 26 的 `SpeechAnalyzer` / `SpeechTranscriber` 接口以及 `Packages/Observability` 的 Swift 6 清单）
- **无需账号与私有配置**：克隆源码后无需 Developer ID 证书，也无需 PostHog / Sentry 账号或 `Config/Observability.plist`。

### 编译运行

```bash
git clone https://github.com/Enconvo/neatshot.git NeatShot
cd NeatShot

# 编译并打包 Universal Release（arm64 + x86_64，生成 dist/*.dmg 与 dist/*.zip，显式临时签名）
ENSHOT_SIGNING_IDENTITY=- ./build.sh

# 或编译当前架构的 Debug 版（适合本地开发，显式临时签名）
ENSHOT_SIGNING_IDENTITY=- zsh scripts/build-debug.sh
```

关于自编译版本的几点说明：

- **诊断遥测与自动更新默认关闭**：未提供 `Config/Observability.plist`（或其中的密钥为空）时，构建不会向应用内写入任何遥测配置，统计与崩溃上报保持关闭；未设置 `ENSHOT_FEED_URL` 时，`Info.plist` 不包含 `SUFeedURL`，自编译应用不会检查官方更新源。
- **链接分享默认关闭**：未设置 `ENSHOT_SHARE_SERVER` 时，`Info.plist` 不包含 `ShareServer`，自编译版本不启用「拷贝链接」（macOS 系统的「共享…」菜单不受影响）。如需开启，请先按 [cloud/share/README.md](cloud/share/README.md) 部署你自己的 `cloud/share` Cloudflare Worker，再在编译时传入你的服务器地址：`ENSHOT_SHARE_SERVER=https://share.example.com ENSHOT_SIGNING_IDENTITY=- ./build.sh`（同样适用于 `scripts/build-debug.sh`）。
- **签名与权限提示**：签名脚本不会静默退回临时（ad-hoc）签名。使用 `ENSHOT_SIGNING_IDENTITY=-` 显式临时签名无需证书，但每次重新编译都会改变应用的签名标识，macOS 在重建后会再次询问隐私权限（录屏、辅助功能、麦克风）以及钥匙串访问权限。如需在多次重建之间保留权限与钥匙串访问，可传入自己的签名证书：`ENSHOT_SIGNING_IDENTITY="你的证书名称" ./build.sh`。

### 本地测试

```bash
# 运行指定回归测试套件（无需远程机器或真实账号）
ENSHOT_TEST_ONLY=Observability,AppWindows,Localization,MCP,ImageCompression,WebP,ShareLink,OpenImage,SpokenLabels,EmbeddedCapture zsh Tests/run.sh

# 运行全部本地回归检查
zsh Tests/run.sh

# 独立验证 NeatShotKit Swift Package
swift build --package-path Packages/NeatShotKit

# 检查多语言文案完整性与格式参数
python3 -B scripts/l10n.py check

# Cloudflare Worker 测试与官网构建（需要 Node.js 22+）
(cd cloud/share && npm ci && npm test)
(cd cloud/voice && npm ci && npm test)
(cd website && npm ci && npm run build)
```

更多贡献规范见 [CONTRIBUTING.md](CONTRIBUTING.md)，安全漏洞披露见 [SECURITY.md](SECURITY.md)，第三方依赖与许可清单见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。

---

## 🎙️ 语音标注（Spoken Labels）

开启「画完即说」后，在截图浮层或编辑器中画完图形即可直接说出标注文字，NeatShot 会将其作为普通文本标注加在图形旁，且不保存任何录音文件。

- **本机离线识别（默认，无需 API Key）**：需要 **macOS 26** 且系统中已安装对应语言的 Apple 语音识别模型。音频全程留在本机，不联网。
- **使用你自己的 Soniox API Key（可选）**：前往 **「设置 › 标注 › 语音标注」**（Settings › Annotation › Spoken Labels）填入你自己的 Soniox API Key：
  - API Key 仅保存在本机 macOS **钥匙串（Keychain）** 中，不会写入偏好设置、日志或项目文件。
  - 语音转写费用由 **Soniox 直接向你的账户计费**。
  - 说话时，音频会**从你的 Mac 直接流式发送至 Soniox**（不经过 NeatShot 服务器），仅返回文字结果。
- **如何移除 API Key**：打开 **「设置 › 标注 › 语音标注」**，清空或点击移除已保存的 Soniox API Key，即可从钥匙串删除密钥并立即停止向 Soniox 发送音频（若本机满足离线条件将回退为本机识别）。

---

## ✨ 功能特性

界面支持 **English、简体中文、繁體中文、日本語**，默认跟随系统语言，也可在「设置 › 通用」中切换（重启 NeatShot 后生效）。

| 功能 | 说明 |
| --- | --- |
| **截图模式** | 区域、窗口（保留圆角与透明阴影）、全屏、滚动长截图、截取并识别文字、屏幕取色、录制操作教程；截图浮层顶部的模式栏可点选，`Tab` / `⇧Tab` 循环切换，支持 3 / 5 / 10 秒延时与「截图时显示光标」。 |
| **选区与放大镜** | 悬停自动识别窗口并显示应用名与尺寸；拖拽框选，8 个控制点微调，方向键逐像素移动，`⇧` 锁定比例；9×9 像素放大镜显示坐标及 HEX / RGB，`C` 复制颜色、`⇧` 切换格式。 |
| **11 种标注工具** | 矩形 `R`、椭圆 `E`、箭头 `A`、线条 `L`、画笔 `P`、荧光笔 `H`、马赛克 `M`、模糊 `B`、文字 `T`、步骤编号 `S`、聚光 `F`；已画的标注可选中、移动、改色、复制或删除，支持撤销 / 重做与语音标注。 |
| **截后快捷浮层** | 截图后在角落显示卡片堆叠：复制、保存、编辑、贴图、识别文字、美化；直接拖动卡片到 Finder、聊天或文档即交付 PNG。可设置位置与自动隐藏时间，悬停时暂停倒计时。 |
| **编辑器与美化** | 可编辑项目、裁剪、图层排序、缩放与非破坏性美化。`⌘I` 加入图片，`⌘⇧I` 直接截图并插入当前编辑器；可撤销，不产生额外历史记录或剪贴板写入。美化预设支持 `.neatshotpreset` 文件导入导出，并携带自己的背景图片。 |
| **录屏与视频编辑** | 录制 MP4（H.264 / HEVC，最高 120 fps）或 GIF，分离录制麦克风与系统音频，支持摄像头浮窗、点击光圈、按键提示；编辑器支持点击自动缩放、遮挡马赛克、剪辑加速、完整显示 / 填满画布 / 跟随指针三种构图及命名外观预设。 |
| **Finder 服务** | 选中图片后，在「服务」菜单选择用 NeatShot 标注、贴图或复制文字；支持最多 12 张图片，按选择顺序处理。 |
| **窗口切换** | 编辑器、历史、设置等工作窗口打开时显示 Dock 图标，可从 Dock 找回最小化的窗口；关闭最后一个工作窗口后恢复菜单栏模式。 |
| **截图历史** | 主窗口「历史」按日期分组，支持按名称、OCR 文字与二维码搜索，按类型 / 有文字 / 已标注 / 已贴图筛选；可重命名、复制、作为文件拷贝、导出、贴图、在访达中显示、拖出交付和批量删除。可设置保留天数并查看占用空间。 |
| **贴图** | 截图或剪贴板图片置顶悬浮：滚轮 / 触控板缩放（25%–400%）、透明度 20%–100%、锁定后点击穿透（`⌘L`）、悬停工具栏和右键菜单；主窗口「屏幕贴图」页集中管理。 |
| **文字与二维码识别** | 本地 Vision 识别，图片上以文本块高亮，点击块即复制；可保留换行、切换识别语言，二维码卡片支持复制与打开 http(s) 链接。 |
| **像素检查器** | 测量（标尺、参考线吸附、尺寸列表）、取色（HEX / RGB / HSL、最近颜色）与叠图对比（透明度、差值混合），尺寸采用原图物理像素。 |
| **滚动长截图** | 框选滚动区域后手动或自动滚动，HUD 实时预览拼接结果、每帧重叠率与 60000 px 进度；匹配不确定时可重拍本帧或手动指定重叠；`Space` 下一帧、`Enter` 完成、`Esc` 取消。 |
| **操作教程录制** | 顶部胶囊显示计时、步数、暂停 / 继续 / 完成；每次点击自动截图并标记位置，步骤标题使用被点击元素的名称（需辅助功能权限）。教程编辑器支持拖拽排序、合并、删除、遮挡敏感区域、移动标记与标记颜色，导出 HTML、Markdown 或 PDF。 |
| **手机屏幕采集** | 数据线连接 iPhone / iPad，或开启 USB 调试并安装 `adb` 的 Android 手机，在 Mac 窗口中实时预览、带/不带设备边框截图及录屏。 |
| **全局快捷键** | 区域 `⌥Z`、窗口 `⌥⇧Z`、全屏 `⌥⌘Z`、滚动 `⌃⌥S`、识别文字 `⌃⌥T`、录屏 `⌃⌥M`、录制教程 `⌃⌥R`、取色 `⌃⌥C`、贴图剪贴板 `⌃⌥V`、手机采集 `⌃⌥P`，均可在「设置 › 截图与快捷键」中录制修改；被其他应用占用时会提示。 |
| **截图后操作与保存** | 可设置截图后复制、显示浮层、自动保存到文件夹或直接打开编辑器；保存格式 PNG / JPEG / HEIC，文件名模板支持 `{date}` `{time}` `{app}` `{title}` `{size}`。 |
| **URL 自动化** | 在「设置 › 自动化」开启后，可通过 `neatshot://capture?mode=area&then=copy`、`neatshot://ocr` 等链接从快捷指令、Raycast 或脚本触发（默认关闭；旧的 `enshot://` 链接仍然可用）。 |
| **AI 助手（MCP）与命令行** | 内置 MCP 服务器和 `neatshot` 命令行工具：Claude Desktop、Claude Code、Cursor 或脚本可调用 NeatShot 截图、框选、长截图、读取文字与二维码、贴图、录屏和查询历史（默认关闭，见下文）。 |

菜单栏图标在录制教程时显示计时与步数、在长截图时显示帧数；菜单顶部显示最近 3 张截图，点击打开编辑器、拖出即交付 PNG。

截图仅保存选中的区域，位于 `~/Library/Application Support/ENShot/Captures/`；教程位于同目录的 `Guides/`。截图需要录屏权限；自动滚动和教程中的元素名称还需要事件控制授权，在 macOS 14–26 中位于「辅助功能」，macOS 27 中显示为「设备控制与数据访问」。首次启动的引导会逐项说明并检测授权状态。

长截图按纵向重叠内容拼接，固定顶栏和底栏只保留一次；动态画面、重复纹理或重叠不足可能无法可靠匹配，此时会提示重拍或手动指定重叠。最大高度 60000 px、总面积 1 亿像素。教程只记录点击及画面，不记录键入文字；单份最多 200 步或 256 MB。

---

## 🤖 在 AI 助手中使用 NeatShot（MCP）

NeatShot 自带 [Model Context Protocol](https://modelcontextprotocol.io) 服务器（stdio），让 AI 助手直接截取屏幕、读取文字。

1. 在「设置 › 自动化 › AI Assistants and Command Line」打开 **Allow AI assistants and the command line**（默认关闭）。需要录屏时再打开 **Allow screen recording from AI assistants**。
2. 点击 **Copy Configuration**，粘贴到 Claude Desktop（`claude_desktop_config.json`）、Cursor（`~/.cursor/mcp.json`）等应用的 MCP 设置中：

```json
{"mcpServers":{"neatshot":{"command":"/Applications/NeatShot.app/Contents/MacOS/NeatShot","args":["--mcp"]}}}
```

Claude Code 可用：`claude mcp add neatshot -- /Applications/NeatShot.app/Contents/MacOS/NeatShot --mcp`。

`NeatShot --mcp` 只负责协议，不打开界面、不自己截图：它通过 `~/Library/Application Support/ENShot/mcp.sock`（仅当前用户可连接）把调用转给正在运行的 NeatShot，必要时在后台启动它。因此录屏权限始终属于 NeatShot，而不是 AI 助手应用；NeatShot 自己的界面也不会出现在截图里。每个助手第一次调用时，NeatShot 会提示「<助手> is using NeatShot」。

| 工具 | 作用 |
| --- | --- |
| `list_displays` | 列出显示器：id、名称、frame（全局坐标，主显示器左上角为原点）、缩放比例、是否主显示器 |
| `list_windows` | 列出屏幕上的窗口（不含 NeatShot 自己的）：id、应用、标题、frame；可按 `app` 过滤 |
| `capture_screenshot` | 截取 `screen`（可选 `display_id`）、`window`（`window_id`，或 `app` + 可选 `title`；`shadow` 保留窗口阴影）或 `region`（`x` `y` `width` `height`）；可设 `delay_seconds`（0–10）、`include_cursor`、`format`（png / jpeg）、`max_dimension`（默认 1568）、`save_to_history`（默认是）、`copy_to_clipboard`。返回图片及保存路径、尺寸、capture id |
| `capture_area_interactive` | 打开截图遮罩让用户自己框选，用户完成或取消后才返回；`timeout_seconds`（默认 120）到时自动取消 |
| `scrolling_capture` | 自动滚动指定窗口（`window_id` 或 `app`，默认指针下的窗口）并拼接长截图，返回缩小后的图片和完整图片路径；`max_seconds`（默认 90）。需要辅助功能授权 |
| `recognize_text` | 本地 Vision 识别目标区域、历史截图（`capture_id`）或图片文件（`file_path`）中的文字；`include_boxes` 时附带文本块位置 |
| `read_qr_codes` | 读取目标区域、历史截图或图片文件中的二维码 |
| `list_recent_captures` | 最近的截图：id、日期、类型、尺寸、路径、文字摘要；`limit`、`query`（与历史搜索相同） |
| `get_capture` | 按 id 取回历史截图（按 `max_dimension` 缩小）及其信息 |
| `pin_image` | 把历史截图、图片文件或剪贴板图片贴到屏幕上 |
| `open_in_editor` | 在编辑器中打开历史截图或图片文件（文件会加入历史） |
| `copy_to_clipboard` | 把历史截图复制到剪贴板 |
| `start_screen_recording` / `stop_screen_recording` | 录制屏幕 / 窗口 / 区域（可选麦克风、系统声音、摄像头、点击、按键、GIF、最长时长），结束后返回视频路径；录制时始终显示 NeatShot 的录制边框与控制条 |
| `get_recording_status` | 当前录制状态、已录时长、录制区域，以及由谁开始 |
| `get_video_edit` | 读取历史视频的编辑参数、尺寸、时长与 `revision` |
| `set_video_edit` | 局部修改编辑参数；省略的字段保留，数组替换，`null` 清除可选项；可传 `expected_revision` 拒绝过期写入。打开中的视频编辑器会同步更新 |
| `export_recording` | 按当前编辑导出 MP4 / GIF，返回本地文件路径；支持分辨率、帧率、编码器与质量选择，不修改原视频，不上传 |
| `list_phones` | 列出用数据线连接的 iPhone、iPad 和开启 USB 调试的 Android 手机 |
| `capture_phone_screenshot` | 截取已连接手机的屏幕：`device`（id 或名称的一部分，默认第一台）、`device_frame`（加设备边框）、`format`、`max_dimension`、`save_to_history`（默认是）、`copy_to_clipboard`。不需要屏幕录制授权；iPhone / iPad 需要摄像头授权 |

调试：`scripts/mcp-smoke.py`（在装有 NeatShot 的 Mac 上运行，加 `--record` 同时测试录屏）以真实 stdio 客户端逐个调用以上工具。

---

## ⌨️ 命令行工具（CLI）

`neatshot` 与 MCP 走同一个开关、同一个本地连接、同一套处理逻辑：它只解析参数和打印结果，截图、识别和录屏都由正在运行的 NeatShot 完成（未运行时在后台启动）。

安装：在「设置 › 自动化」点击 **Install Command Line Tool**，NeatShot 请求管理员密码后创建 `/usr/local/bin/neatshot` 链接；拒绝时改装到 `~/.local/bin/neatshot` 并提示把它加入 `PATH`。也可以自己在终端执行设置页显示的命令：

```sh
sudo mkdir -p /usr/local/bin && sudo ln -sf '/Applications/NeatShot.app/Contents/MacOS/NeatShot' /usr/local/bin/neatshot
```

不安装也能用：`/Applications/NeatShot.app/Contents/MacOS/NeatShot --cli <命令>`。

```sh
neatshot capture screen                              # 截取主显示器，存入历史并打印路径
neatshot capture window --app Safari -o safari.png   # 截取 Safari 窗口并另存一份
neatshot capture region --rect 0,0,800,600 --format jpg -o shot.jpg --no-history
neatshot capture area --clipboard                    # 让你框选，完成后打印路径并复制
neatshot phones                                      # 列出已连接的手机
neatshot capture phone --frame -o phone.png          # 截取手机屏幕并加设备边框
neatshot ocr screen                                  # 识别屏幕上的文字
neatshot ocr invoice.png --json                      # 识别图片文件，输出文本块和位置
neatshot qr --capture 8A1F0C2E-…                     # 读取历史截图中的二维码
neatshot scroll --app Safari -o page.png             # 自动滚动拼接长截图，完成后打印路径
neatshot record start window --app Keynote --mic --clicks
neatshot record stop -o demo.mp4
neatshot record edit --capture CAPTURE_ID --json       # 包含编辑参数与 revision
neatshot record edit --capture CAPTURE_ID --set edit.json --if-revision REVISION
neatshot record export --capture CAPTURE_ID -o edited.mp4 --resolution 1080p
neatshot pin --clipboard                             # 贴图剪贴板中的图片
neatshot edit shot.png                               # 用编辑器打开
neatshot history --limit 5 --query invoice --json
neatshot displays && neatshot windows --app Finder
neatshot open settings
```

每个命令都有 `neatshot <命令> --help`。默认输出便于阅读，`--json` 输出机器可读的 JSON；错误写到 stderr。退出码：`0` 成功、`1` 失败或取消、`2` 参数错误、`3` 缺少权限、`4` 设置中未开启、`5` 无法连接 NeatShot。坐标为点（pt），以主显示器左上角为原点。`record start/stop/status` 还需打开 **Allow screen recording from AI assistants**；编辑、导出已有视频只需自动化总开关。`record start` 的声音、摄像头、点击和按键只在给出对应参数时开启。命令行输出为英文。

---

## 📦 下载安装官方安装包

1. 前往 [NeatShot 官网下载页](https://neatshot.app/download/) 下载最新版 Universal DMG，同时支持 **Apple Silicon** 与 **Intel** 芯片。
2. 双击打开 `.dmg`，将 **`NeatShot.app`** 拖入 **`Applications`（应用程序）** 文件夹。
3. 官网正式安装包使用 Developer ID 签名并经过 Apple 公证。保留 macOS 的安全检查，按系统提示打开应用即可。
4. 首次截图时，请按系统提示在 **「系统设置 -> 隐私与安全性 -> 录屏与系统录音」** 中勾选授权 `NeatShot`。

---

## ⌨️ 快捷键一览

| 快捷键 / 操作 | 功能说明 |
| :--- | :--- |
| `⌥Z` / `⌥⇧Z` / `⌥⌘Z` | 区域 / 窗口 / 全屏截图（全局，可在设置中修改） |
| `⌃⌥S` / `⌃⌥T` / `⌃⌥M` / `⌃⌥R` / `⌃⌥C` / `⌃⌥V` / `⌃⌥P` | 滚动长截图 / 识别文字 / 录屏 / 录制教程 / 屏幕取色 / 贴图剪贴板图片 / 手机采集 |
| `Tab` / `⇧Tab` | 截图浮层中切换截图模式 |
| 单击窗口 / 拖拽 | 选中鼠标下的窗口 / 自由框选 |
| `R E A P H M B T S F` | 选区锁定后切换标注工具 |
| `↩` 或双击选区 / `⌘C` | 完成并复制 |
| `⌘S` | 保存到设置中的文件夹 |
| `⌘Z` / `⇧⌘Z` | 撤销 / 重做 |
| `Esc` / 右键 | 取消选区或退出截图 |
| `C` / `⇧`（放大镜） | 复制当前像素颜色 / 切换 HEX、RGB、HSL |
| 编辑器 `V` / `C` | 选择 / 裁剪 |
| 贴图 `⌘L` / 滚轮 / `Esc` | 锁定点击穿透 / 缩放 / 关闭 |

---

## 📄 开源协议

本项目基于 [MIT License](LICENSE) 开源。第三方组件及协议信息见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。
