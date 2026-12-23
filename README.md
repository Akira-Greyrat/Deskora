# Deskora

Deskora 是一款面向 Windows 11 的离线桌面美化工具。把散落在不同文件夹里的素材拖进资源库，预览鼠标指针、输入法皮肤和壁纸，再把整套搭配打包分享。

**当前为预览版。** 可以在应用内编辑、保存和分享方案。Windows 自动应用和还原仍处于关闭状态，输入法候选窗为模拟预览。各模块的验证进度见[发布验收记录](docs/qa/release.md)。

## 制作第一套方案

1. 在「资源库」导入图片、指针、图标或声音。按 `Ctrl+F` 搜索，点击资源查看详情。
2. 打开「输入法皮肤」选择模板，调整背景、文字颜色和候选框大小。按 `Ctrl+S` 保存，或按 `Ctrl+E` 导出单独的 `.imeskin` 文件。
3. 在「鼠标指针」核对角色与热点，在「其他美化」编辑壁纸、图标、系统配色和事件声音。
4. 打开「我的方案」选择要包含的版本，检查预览后导出 `.zyscheme`。接收方可以选择其中一部分，也可以导入整套方案。

Deskora 沿用已有的 `.imeskin` 和 `.zyscheme` 格式。新安装的资源库位于 `%APPDATA%\Akira-Greyrat\Deskora\library`。如果本机已有旧版资源库且新目录尚未建立，程序会直接使用旧库，保留已有的收藏、版本和本机路径。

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

## 许可证

本项目采用 [GNU GPL v3.0](LICENSE)。
