# VoiceShow

**面向 Apple Silicon 的本地声音克隆与对比评测工作台。**

VoiceShow 将参考声音管理、多模型生成、盲听评分和实验记录整合到一个桌面应用中，帮助你在相同输入下比较不同模型，选择适合目标场景的声音克隆方案。

应用使用 Rust + Tauri 2 构建，内置 React 界面与 Python 推理环境。双击 `VoiceShow.app` 即可使用，模型进程由应用统一管理，无需单独启动前端、后端或模型服务。

[快速开始](#快速开始) · [支持的模型](#支持的模型) · [评测方法](#评测方法) · [源码构建](#源码构建) · [常见问题](#常见问题)

## 核心能力

- **参考声音管理**：导入音频、预览试听、维护逐字转录；统一转换为单声道 24 kHz PCM WAV。
- **多模型对比**：用同一段参考声音和测试文本，对比 Qwen3-TTS 0.6B、1.7B，并可扩展 F5-TTS。
- **批量实验**：组合模型、文本和重复次数，串行生成音频，记录随机种子、语速、时长、耗时与 RTF。
- **盲听评测**：随机排列并隐藏模型身份，分别评价音色相似度、自然度和清晰度，保存评分后揭晓结果。
- **实验留档**：保存参考音频副本、转录、生成参数、音频结果和评分，通过系统保存窗口导出 CSV。
- **本机运行**：Rust 管理 SQLite、任务队列和模型生命周期，支持取消实验、释放模型内存及退出清理。

当前功能聚焦参考音频驱动的克隆推理与人工听评，尚未包含模型训练、微调或自动质量评测。

## 快速开始

### 运行要求

| 项目 | 要求与说明 |
| --- | --- |
| 设备 | Apple Silicon Mac（arm64） |
| 操作系统 | 当前内置 MLX 运行环境要求 macOS 26 或更高；已在 macOS 26.4.1 验证 |
| 运行环境 | 完整应用包内置 Python、MLX 和 FFmpeg，日常使用无需安装 Node.js 或 Rust |
| 模型权重 | 首次使用时从 Hugging Face 下载；已有缓存可复用，权重独立于应用包存放 |
| 内存与磁盘 | 需求取决于模型及已加载的权重数量；可先用 0.6B 建立基线，再测试 1.7B |

当前构建面向 Apple Silicon；Intel Mac、Windows、Linux 以及更早 macOS 版本尚未完成发布验证。

### 完成第一组实验

已安装的应用位于 `~/Applications/VoiceShow.app`，可在 Finder 中双击打开，也可运行：

```bash
open ~/Applications/VoiceShow.app
```

1. **添加参考声音**：使用本人或已获授权的声音，建议选择 5–10 秒清晰单人录音，并逐字填写音频中的内容。
2. **输入测试文本**：每行一条，也可从内置测试句库选择日常对话、长句、数字、绕口令或中英混合文本。
3. **选择模型和参数**：首次可选择 Qwen3-TTS 0.6B，保持语速 `1.0×`、随机种子 `42`、重复次数 `1`。
4. **开始实验**：应用按队列生成并自动保存结果；展开实验记录即可播放音频、查看耗时或导出 CSV。
5. **进行盲听**：选择同一组文本与重复轮次，为各条音频填写三个维度的评分并保存，再揭晓模型身份。

“本机模型”中的“可使用”表示推理环境检查通过。模型权重在首次生成时加载；未缓存的权重仍需下载，首次实验通常耗时更长。

## 支持的模型

| 模型 | 推理引擎 | 用途 | 当前状态 |
| --- | --- | --- | --- |
| Qwen3-TTS · 0.6B | MLX Audio / Apple MLX | 轻量基线，便于快速迭代实验 | 默认内置运行环境，已验证真实生成 |
| Qwen3-TTS · 1.7B | MLX Audio / Apple MLX | 与 0.6B 在相同输入下对比 | 默认内置运行环境，已验证真实生成 |
| F5-TTS · v1 Base | PyTorch / Apple MPS | 对比另一类克隆模型 | 可选适配，需单独安装并验证 |

Qwen 使用支持参考音频克隆的 **Base 4bit** 权重：

- [mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit)
- [mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit)

桌面界面提供中文、英文和自动识别三个语言选项。F5 根据输入文本判断语言，不使用显式语言选择参数。

### 输入与实验边界

| 项目 | 当前限制 |
| --- | --- |
| 参考音频格式 | WAV、MP3、M4A、FLAC、WebM 等可由内置 FFmpeg 解码的格式 |
| 参考音频大小 | 不超过 32 MiB |
| 参考音频时长 | Qwen：2–30 秒；F5：2–12 秒；按实际解码时长校验 |
| 参考转录 | 创建实验时必填，不超过 2,000 个字符 |
| 测试文本 | 每组 1–10 条，每条不超过 500 个字符，合计不超过 3,000 个字符 |
| 重复次数 | 1–3 次；第 n 次使用基础种子 + n − 1 |
| 输出语速 | 0.5–2.0×，通过 FFmpeg 后处理实现 |

## 评测方法

建议围绕实际使用场景建立固定测试集，分别观察音色、韵律、发音和稳定性。一次满意的输出不足以代表模型在所有文本上的表现。

### 公平对比

1. 固定参考音频、逐字转录、测试文本、目标语言与输出语速；比较原生表现时保持 `1.0×`。
2. 各模型先预热一次，再比较后续实验的耗时。
3. 用相同种子设置进行对照，并通过重复实验观察结果波动。相同种子不保证跨模型、版本或设备得到一致结果。
4. 先完成盲听评分，再查看模型身份；将发音错误、停顿异常、音色漂移等现象记入备注。

### 评分与性能指标

| 指标 | 含义 |
| --- | --- |
| 音色相似度 | 与参考声音的接近程度，人工 1–5 分 |
| 自然度 | 语气、节奏、重音和停顿是否自然，人工 1–5 分 |
| 清晰度 | 发音是否清楚、准确，人工 1–5 分 |
| 音频时长 | 生成结果的实际播放时长 |
| 总耗时 | 从调用模型到结果校验完成的耗时，包含可能发生的下载、加载、推理和后处理 |
| RTF | 总耗时 ÷ 音频时长，数值越小表示本次生成越快 |

例如，生成一段 10 秒音频耗时 5 秒，RTF 为 `0.5`。此值反映本次完整生成流程，不能直接作为纯模型推理性能。

听评汇总只统计三个维度均已评分的音频，结果代表当前测试集和评测者的主观判断。项目目前未接入自动说话人相似度、ASR 错字率或 MOS 预测。

## 数据与模型管理

### 本地存储

桌面版默认数据目录为：

```text
~/Library/Application Support/com.voiceshow.desktop/
├── voiceshow.sqlite3    # 参考声音、实验参数、运行状态与评分
├── audio/
│   ├── samples/         # 标准化参考音频
│   └── experiments/     # 每次实验的参考副本与生成音频
└── logs/                # 各模型工作进程日志
```

声音、转录、生成结果和评分在本机处理与保存。模型下载需要网络连接，克隆推理使用本机模型。Qwen 权重默认复用 `~/.cache/huggingface/` 中的缓存，不随 `.app` 重复打包；底层缓存位置可受 `HF_HOME` 等 Hugging Face 环境变量影响。

备份前先退出应用，再复制整个数据目录，保留数据库和对应音频。单独导出的 CSV 包含实验参数、运行指标和听评结果，音频文件仍位于数据目录中。

### 自定义数据目录

开发或隔离实验时，可先退出应用，再用绝对路径设置 `VOICESHOW_DATA_DIR`：

```bash
VOICESHOW_DATA_DIR="$HOME/VoiceShowData" \
  "$HOME/Applications/VoiceShow.app/Contents/MacOS/voiceshow-desktop"
```

该配置只影响本次进程的数据目录，不会迁移现有数据或改变模型权重缓存位置。

### 旧版数据迁移与任务恢复

首次启动桌面版时，如果未设置自定义数据目录、目标目录尚无数据库，且构建时源码目录中的 `data/voiceshow.sqlite3` 仍可访问，应用会复制原有数据。已有桌面数据库时不会覆盖，原始数据会保留。

正常退出会取消未完成任务并关闭模型进程；异常退出后，已开始但未完成的实验会在下次启动时标记为失败或部分完成，并保留已完成结果。中断的生成不会自动续跑，需要重新创建实验。

## 技术架构

```mermaid
flowchart LR
    UI[内置 React 界面] <-->|Tauri IPC| Core[Rust 桌面核心]
    Core <--> DB[(SQLite 与本地音频)]
    Core <-->|stdin / stdout JSONL| Worker[Python 模型工作进程]
    Worker --> Qwen[Qwen3-TTS / MLX]
    Worker --> F5[F5-TTS / MPS · 可选]
    Worker --> FFmpeg[内置 FFmpeg]
```

- **Rust**：负责窗口与原生保存对话框、数据持久化、音频校验、串行任务队列、评分导出及进程回收。
- **React + TypeScript**：构建后作为静态资源嵌入应用，通过 Tauri IPC 调用 Rust。
- **Python**：复用 MLX Audio / F5-TTS 的推理实现，通过标准输入输出与 Rust 通信。
- **FFmpeg**：负责参考音频标准化与输出语速处理，连同所需动态库打包进应用。

桌面运行链路不启动 HTTP 服务。模型按需加载，在“本机模型”页可释放已加载权重；串行生成不代表先前模型会自动卸载，连续对比多个模型时应留意内存占用。

## 源码构建

以下步骤用于修改代码或重新打包。日常使用已构建的应用可跳过本节。

### 前置依赖

| 依赖 | 说明 |
| --- | --- |
| Node.js | 建议 22 或更高，用于界面构建与 Tauri CLI |
| Rust / Cargo | 稳定版工具链，用于编译桌面核心 |
| Xcode Command Line Tools | 提供编译及打包所需的系统工具 |
| Python 3.11 / uv | 推荐由 uv 管理独立解释器；当前可迁移运行环境按此方式构建验证 |
| FFmpeg / ffprobe | 构建时需位于 PATH 中；桌面开发模式使用 `/opt/homebrew/bin/ffmpeg` |

构建脚本会调用 `otool`、`install_name_tool` 和 `codesign`，复制并修正 FFmpeg 的动态库依赖。使用其他 Python 发行版时，需要另行验证打包后的可迁移性。

### 构建并安装

在项目根目录执行；下列命令假设 Node.js、Rust、Xcode 命令行工具及 Homebrew 已就绪：

```bash
# 安装音频工具与 Python 环境管理工具
brew install ffmpeg uv
uv python install 3.11

# 安装锁定的 JavaScript 依赖与 Qwen 推理环境
npm ci
npm --prefix frontend ci
npm run model:setup

# 编译界面、准备内置运行环境、构建 macOS 应用
npm run desktop:build

# 安装到 ~/Applications 并打开
npm run desktop:install
```

构建产物：

```text
src-tauri/target/release/bundle/macos/VoiceShow.app
```

`desktop:build` 打包 Python / MLX、模型调用代码、FFmpeg 及其依赖，**不打包模型权重**。当前采用本机 ad-hoc 签名，尚未配置 Developer ID 签名和 Apple 公证。

### 可选：加入 F5-TTS

```bash
npm run model:setup:f5
npm run desktop:build
npm run desktop:install
```

F5 使用独立的 `.venv-f5`，与 Qwen 的 `.venv-mlx` 隔离。构建时若检测到 F5 环境，会将其一同打包；安装后需在实际设备上验证 MPS 推理。

### 开发与验证

| 命令 | 用途 |
| --- | --- |
| `npm start` | 打开已安装应用；未安装时尝试打开本地构建产物 |
| `npm run dev` | 编译界面并启动 Tauri 开发模式 |
| `npm run build` | 单独编译 TypeScript / React 界面 |
| `npm test` | 运行 Rust 核心与模型进程生命周期测试 |
| `npm run desktop:prepare` | 单独准备待打包的 Python 与音频运行环境 |

`npm run dev` 使用预编译界面，不启动 Vite 开发服务；修改界面后需重新运行该命令。Rust 测试覆盖实验记录、评分与导出、输入校验、取消清理、旧数据恢复，以及模型进程的停止、重启和超时处理。包含音频转换的测试需要 FFmpeg，模型进程测试使用隔离的模拟工作进程。

当前已完成两款 Qwen 模型的真实生成验证，以及桌面端音频导入、生成播放、CSV 保存和关闭进程清理验证。人工评分用于衡量克隆质量，功能测试本身不构成模型效果排名。

旧网页版保留 `npm run web:dev`、`npm run web:start` 和 `npm run test:web` 作为兼容开发入口；其依赖由 `npm run setup` 安装，桌面版不依赖该运行链路。

## 项目结构

```text
VoiceShow/
├── src-tauri/
│   ├── src/
│   │   ├── core.rs          # SQLite、音频校验、实验队列、评分与 CSV
│   │   ├── models.rs        # 模型进程通信、超时与生命周期管理
│   │   └── lib.rs           # 桌面初始化、原生对话框与 IPC 命令
│   └── tauri.conf.json      # 窗口、资源与应用打包配置
├── frontend/               # React / TypeScript 界面
├── model_bridge/
│   ├── worker.py           # 桌面 JSONL 工作进程
│   ├── inference.py        # 共享 Qwen / F5 推理实现
│   └── server.py           # 兼容网页版的 HTTP 适配
├── scripts/
│   ├── setup.mjs           # Python 依赖与独立模型环境安装
│   ├── prepare-desktop.py  # Python、FFmpeg 和动态库打包
│   └── desktop.mjs         # 应用安装与启动
├── backend/                # 兼容网页版的 FastAPI 实现
└── API_CONTRACT.md         # 桌面 IPC 与兼容 HTTP 接口约定
```

接口和数据字段见 [API_CONTRACT.md](API_CONTRACT.md)。`src-tauri/runtime/`、编译产物、虚拟环境、模型缓存及实验数据均不纳入版本控制。

## 常见问题

| 现象 | 排查方式 |
| --- | --- |
| 模型显示可使用，首次生成仍较慢 | 环境检查不包含权重加载。首次生成可能下载并加载模型，查看数据目录中的 `logs/` 了解具体进度或错误。 |
| F5 显示待准备 | 安装可选 F5 环境后重新构建并安装应用；默认可先使用两款 Qwen 模型。 |
| 参考音频无法导入或实验无法开始 | 检查实际音频时长、文件大小、是否接近静音，以及是否已填写准确转录；选择 F5 时参考音频不能超过 12 秒。 |
| 多模型对比时内存占用较高 | 在实验结束后释放暂时不用的模型内存，或退出应用；先用 0.6B 和短文本缩小问题范围。 |
| 找不到实验结果或日志 | 检查默认数据目录；如果使用过 `VOICESHOW_DATA_DIR`，确认本次启动时指向相同目录。 |
| 修改界面后窗口未更新 | 重新运行 `npm run dev`；使用安装版时，重新构建并执行 `npm run desktop:install`。 |

## 依赖与许可

VoiceShow 基于以下项目与模型构建：

- [Tauri 2](https://v2.tauri.app/)：Rust 桌面应用框架。
- [Qwen3-TTS](https://github.com/QwenLM/Qwen3-TTS)：Qwen 声音克隆模型。
- [MLX Audio](https://github.com/Blaizzy/mlx-audio)：Apple Silicon 上的音频模型推理。
- [F5-TTS](https://github.com/SWivid/F5-TTS)：可选声音克隆模型及推理实现。
- [FFmpeg](https://ffmpeg.org/)：音频解码、标准化与变速处理。

本仓库目前尚未提供 `LICENSE` 文件。第三方代码、预训练权重和音频素材分别适用各自许可，具体条款见对应项目、模型卡和素材授权说明。
