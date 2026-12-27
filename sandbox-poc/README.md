# VoiceShow Probe · macOS 沙盒配音验证

需要固定声音或切换角色时，请打开独立的 [CustomVoice 音色对比版](CustomVoice/README.md)。[九音色试听对照表](dist/custom-results/index.html) 可按音色或文案连播。以下数据仍为原先的 Base 验证结果。

Qwen3-TTS 0.6B Base 4bit 在启用 App Sandbox、没有网络和麦克风权限的 macOS 应用内完成了中文语音合成。SwiftUI、Swift 分词、C++ MLX / Metal 推理及 AVFoundation 写入 WAV 均在同一进程内运行。本目录独立于 VoiceShow 桌面版，应用标识为 `com.voiceshow.qwen-sandbox-probe`，不会读取旧版数据库、声音或配音记录。

## 本机试用

双击 [VoiceShow Probe.app](dist/VoiceShow%20Probe.app)，输入一两句中文，按 ⌘ Enter。生成后可试听、暂停或在访达中显示 WAV。窗口限制 50 字，单次最多 24 秒，超出生成上限会报错。仅保留最近一次试听的 `preview.wav`。本次使用 Base 模型，无参考录音、无指定说话人，换文案时音色可能改变。

## 实测

2026-12-26 在 Apple M5 Pro、64 GB、macOS 26.4.1 上运行。离线应用占约 1.8 GiB，含模型、语音解码器和 Metal 算子。样本均为 24 kHz、单声道、16 位 PCM WAV。

| 样本 | 音频时长 | 生成用时 | 实时率 | MLX 峰值 |
| --- | ---: | ---: | ---: | ---: |
| [你好，欢迎使用语音工作室……](dist/results/sample.wav) | 6.08 秒 | 1.28 秒 | 0.210 | 1.44 GiB |
| [天刚亮，街角的面包店就开门了。](dist/results/morning.wav) | 4.08 秒 | 1.00 秒 | 0.245 | 1.39 GiB |
| [早晨的阳光穿过窗帘……](dist/results/longer.wav) | 9.20 秒 | 1.92 秒 | 0.209 | 1.95 GiB |
| [第一条沿用种子 42 重跑](dist/results/repeat.wav) | 6.08 秒 | 1.50 秒 | 0.246 | 1.44 GiB |

每行均启动一个新进程。用时从应用开始处理文案到写完 WAV，含分词、模型加载、推理和解码，未含应用启动或代码签名检查。实时率为生成用时除以音频时长。系统文件和 Metal 缓存可能已预热。首次开发验证约 3.44 秒生成 6.08 秒，最终图形窗口另一次实测为 3.54 秒。MLX 峰值只统计 MLX 分配的活跃缓冲，不等同于整个进程的内存占用。不同设备、系统和负载会影响数据。

[本轮原始报告](dist/results/report.json) 中首条和复测的 PCM 摘要相同，另两段不同。三段录音经试听，均读出了对应文案。图形界面示例与命令行生成的 WAV 逐字节相同。分词器开发期间另用本地 Transformers 分词器作为对照，310 组输入一致。数值对照使用的 Python 不进入应用包。

## 复现

从仓库根目录执行以下命令。仅构建本目录中的测试应用，不安装到 Applications。

```bash
cd sandbox-poc
./build.sh
node verify.mjs
open 'dist/VoiceShow Probe.app'
```

- 构建使用 Apple Silicon 和 Xcode 26.6。最低系统版本 26.2 取决于本机已有的 MLX 0.32.4 原生动态库。默认从 `../.venv-mlx/lib/python3.11/site-packages/mlx` 读取头文件、两个原生动态库和已编译的 Metal 库。可指定 `MLX_ROOT` 指向包含 `include/` 和 `lib/` 的相同版本目录。编译及运行均不调用 Python。
- 默认使用 Hugging Face 本地缓存中的 [Base 固定版本](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit/tree/0d6bb6fe33f92d47a507e23b9148940e8366ab5b)。也可指定 `QWEN_MODEL_DIR` 指向该快照。构建会复制所需文件、解引用缓存链接并校验两个权重文件的 SHA-256。依赖说明见 [NOTICES.md](NOTICES.md)。
- Node.js 22+ 只用于宿主侧验证。脚本在应用包外建立可读的 `dist/outside-control.txt`，检查实际签名中仅有沙盒权限。应用通过 Security 框架核实权限，尝试打开该文件，只有系统拒绝访问才继续。实测为 EPERM。文件不存在时不能通过此检查。
- 应用只向自己的容器写入 WAV 和测试记录。脚本从容器中读取结果，校验格式、音频能量、同种子复现及不同文案输出，并再次验证整个包的签名。每次运行会更新 `dist/results/`。窗口试听文件与脚本输出文件独立。
- 本地临时签名没有开发团队标识。开启 Hardened Runtime 的试构建在加载 MLX 动态库时未通过同团队校验，故本次只启用 App Sandbox，未添加关闭库校验等例外权限。正式发布前需要用同一团队的证书签署应用及动态库，再验证分发构建。

## 范围

Base 验证只覆盖短中文文案在 Mac 沙盒中的原生生成。预置音色已在单独的 [CustomVoice 验证版](CustomVoice/README.md) 中实测。未验证声音克隆、长文分段、其他 Mac 配置或 App Store 审核。没有向 Apple 提交构建。
