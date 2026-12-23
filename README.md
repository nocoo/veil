<p align="center"><img src="logo.png" width="128" alt="Veil logo" /></p>
<h1 align="center">Veil</h1>
<p align="center">躲在 macOS 菜单栏的全局实时翻译字幕浮窗</p>
<p align="center"><a href="docs/README.en.md">English</a></p>

## 功能

- **零打扰常驻 MenuBar**：`LSUIElement` 隐藏 Dock 图标，实时展示监听与 Snooze 倒计时状态。
- **自动监听当前默认输出设备**：采用与 `lyre`、`roso` 一致的 `ScreenCaptureKit`（`SCStream`）全局捕获当前系统播放音频（内置扬声器、USB 音箱、耳机、AirPods 无缝跟随）+ Core Audio 播放活跃门控，无声音时不建连、零计费。
- **MAI Streaming + Magpie 翻译**：经 Larky Gateway 连接 Azure `MAI-Transcribe-2-Streaming`（留空 model 由网关自动映射），搭配本机 Magpie（默认 `group/coding`，可配置）SSE 流式翻译成中文等目标语言。
- **覆盖任意窗口的置顶字幕**：`NSPanel`（`.screenSaver` + `.canJoinAllSpaces` + `.fullScreenAuxiliary`）稳定叠在全屏视频与任意应用之上，默认鼠标穿透，一键切换拖动调整位置与宽度。
- **Snooze & 完整样式定制**：支持 5m / 15m / 30m / 1h / 手动暂停，支持位置、宽度、行数、字体、字号、文字颜色、背景色与透明度、圆角、阴影、描边、自动淡出与多套预设。

## 使用

### 构建与测试

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
bash scripts/build.sh
open build/release/Veil.app
```

> 本地开发如需在重新编译后保留 macOS「仅系统音频录制」授权，请传入开发者签名身份：
> `bash scripts/build.sh --sign "Apple Development"`

### 凭证配置

- **Larky MAI**：默认自动依次读取 设置页 → 环境变量 (`LARKY_MAI_BASE_URL` / `LARKY_API_KEY`) → `~/.config/larky/keys/veil.env` → `~/.config/larky/keys/roso.env`。
- **Magpie 翻译**：默认 `http://127.0.0.1:3425/v1`、模型 `group/coding`、Key `magpie`，均可在设置页修改并测试连接。

## 文档

- [架构设计](docs/01-architecture.md)

## 许可证

[MIT](LICENSE)
