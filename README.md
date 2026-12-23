# Deskora

Deskora 是一款面向 Windows 11 的离线桌面美化工具。左侧导航包含鼠标指针、输入法皮肤、桌面背景和我的方案。各模块可以直接选择本地文件。

## Windows x64 便携版

从 [GitHub Releases](https://github.com/Akira-Greyrat/Deskora/releases/latest) 下载文件名以 `windows-x64-portable.zip` 结尾的压缩包。完整解压到有写入权限的文件夹，双击 `Deskora.exe` 即可运行，无需安装 Flutter 或 Visual Studio。

请保留程序旁的 `portable.flag`。便携版把偏好、应用图标选择和资源库保存在同目录的 `UserData` 中，独立于普通版。备份或升级时请先退出程序，再将整个 `UserData` 复制到新版本程序旁。

**移动或删除前**，如果套用过 Windows 鼠标指针，请先在指针详情的「系统指针」中还原。Windows 会记录指针文件的路径，移动后需要重新套用。

## 窗口材质

标题栏与导航使用 Windows 11 原生 Acrylic 材质，透出窗口背后的颜色。系统关闭透明效果时，外围可能显示为纯色。编辑区使用所选主题的背景。

## 偏好设置

左下角的「偏好设置」按分类排列。界面外观提供跟随系统、八套配色和独立主题色。还可调整启动页、导航和设置栏布局、纸张纹理、界面动画、按钮提示、指针套件视图与排序、动态指针和热点预览。更改自动保存。点「返回」或按 Esc 可回到原来的编辑位置。窗口较窄时，右栏收起，点击最小化左侧的分栏图标可展开浮层。

### 应用图标

点击左下角的「偏好设置」，在「应用图标」中选择曜石银、钴蓝或暖瓷白。默认使用暖瓷白。运行中的窗口和应用内的图标会随之更新，Deskora 会记住选择。资源管理器中的程序文件图标固定为暖瓷白，已固定的任务栏快捷方式可能沿用缓存图标。

## 鼠标指针

1. 拖入一个套件文件夹或 ZIP，也可以选择 INF、CUR 或 ANI。识别成功的套件会保存在本机。INF 只用于读取角色映射。使用标准文件名如 `01_Arrow.cur`、`04_Wait.ani` 可自动匹配。未识别或有冲突时，点击状态手动分配后保存。
2. 在列表、卡片和封面之间切换。封面优先使用文件名包含“预览”“封面”“preview”或“cover”的图片，也可在详情中自选。没有封面时根据真实指针生成预览。
3. 在详情中检查 17 种状态，调整基础大小或沿用系统大小，点击“一键套用”可将已分配项写入当前 Windows 用户的指针设置。Deskora 在写入前备份，写入后回读并请求系统刷新。实际显示受 Windows 缩放和应用自身指针影响。可以在右栏“系统指针”中还原上次设置。若发现外部改动，Deskora 会保留外部设置。
4. “保存副本”在本地创建一个版本。“导出”生成可重新导入的 ZIP，包含按角色命名的指针文件、可选封面和尺寸信息。

## 其他模块

- 在“输入法皮肤”顶部打开我的皮肤或选择内置模板“晴屿听潮”，调整背景、文字颜色和候选框大小。按 `Ctrl+S` 保存，按 `Ctrl+E` 导出 `.imeskin`。
- 在“桌面背景”内选择图片和显示方式，也可进入图标、配色、声音子页。图标列表只显示单独导入的 ICO，方案包中的图标随该方案保留。
- “我的方案”从空白方案开始。按需选择各模块，或打开已保存的方案，预览搭配并导出 `.zyscheme`。整套方案和其他模块仍以预览为主，Windows 直接套用仅在鼠标指针详情中开放。

普通版首次安装的本地数据位于 `%APPDATA%\Akira-Greyrat\Deskora\library`。已有旧版数据时普通版沿用原有目录。移除旧页面不会删除之前保存的文件。

## 从源码运行

在 Windows 上安装 Flutter、Dart 3.14.4 或兼容的更高版本，以及 Visual Studio 的「使用 C++ 的桌面开发」工作负载。在项目根目录执行以下命令。

```powershell
flutter pub get
flutter run -d windows
```

## 测试与构建

```powershell
flutter analyze
flutter test
flutter test integration_test/offline_flow_test.dart -d windows
flutter build windows --release
```

构建产物位于 `build\windows\x64\runner\Release\`。启动 `Deskora.exe` 时需保留同目录下的 DLL 和 `data` 文件夹。离线集成测试在临时库中使用模拟桌面验证应用与还原流程。

完成 Release 构建后，在项目根目录用 PowerShell 7 运行 `./tool/package_portable.ps1`，将程序、x64 运行库及许可证打包到 `build/portable/`。

## 许可证

本项目采用 [GNU GPL v3.0](LICENSE)。
