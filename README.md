# VoiceShow · Rust 桌面声音实验室

VoiceShow 现在是 Apple 芯片 Mac 上的 **Tauri / Rust 桌面应用**。双击 `VoiceShow.app` 即可使用，不需要启动 Vite、FastAPI、浏览器或任何 HTTP 模型服务。

## 直接使用

已构建的应用安装在 `~/Applications/VoiceShow.app`。打开后：

1. 添加一段自己的或已获授权的声音，建议 5–10 秒清晰单人录音，并填写逐字转录。
2. 选择 Qwen3-TTS 0.6B、1.7B 中的一组或两组，输入相同测试句。
3. 点击开始实验。应用自动启动模型、串行生成并保存音频与参数。
4. 在盲听页评估音色相似度、自然度和清晰度，保存后揭晓模型；CSV 导出使用系统保存窗口。

Qwen 的 Python / MLX 环境和 FFmpeg 已内置到应用包。首次使用某个模型时自动加载现有 Hugging Face 缓存；缓存缺失时下载对应公开权重。模型推理仍由 Python 实现，Rust 通过应用内部管道调用它，不开放网络端口，也无需单独启动服务。关闭窗口或退出应用时会回收模型进程。在模型页可以主动释放模型内存。

F5 接入口保留，但不是默认内置模型。当前机器如需使用，运行项目中的 `npm run model:setup:f5` 安装环境，再重建应用即可将其一同打包。

## 实验数据

桌面版数据保存在：

```text
~/Library/Application Support/com.voiceshow.desktop/
```

包含 `voiceshow.sqlite3`、`audio/` 和模型 `logs/`。首次打开会将本项目原有 `data/` 导入桌面数据目录；已有桌面数据库时不会覆盖。原始项目数据会保留。

模型权重沿用 `~/.cache/huggingface/`，不用重复存入 `.app`。声音、生成结果和评分均保存在本机；没有付费云端调用。

## 评测说明

- 相似度、自然度、清晰度为人工 1–5 分，不是自动预测分数。
- RTF = 生成总耗时 ÷ 音频时长。首次加载影响耗时，先预热再比较。
- 输出语速使用 FFmpeg 后处理；比较模型原生表现时保持 1.0×。
- 重复次数逐次递增随机种子；相同种子不保证不同模型、版本或设备生成一致。
- 平台接受 2–30 秒参考音频，F5 限 2–12 秒。浏览器录音即使缺少时长元数据，也按实际解码长度校验。
- 草稿、生成参数、参考音频副本和逐字转录会保存，便于复现。

目前没有自动说话人相似度、ASR 错字率或 MOS 预测。用自己的参考声音和目标场景完成盲听后，再选择适合的模型。

## 开发与构建

普通使用只需打开应用。以下命令供修改源码和重新打包使用，需要 Node.js、Rust/Xcode、Python 3.11 和 FFmpeg：

```bash
npm install
npm --prefix frontend install
npm run model:setup
npm run desktop:build
npm run desktop:install
```

`desktop:build` 编译内置界面、准备 Python / MLX 环境和 FFmpeg 全部动态库，然后生成 macOS 应用。模型权重不打包。产物在 `src-tauri/target/release/bundle/macos/VoiceShow.app`。

```bash
npm start            # 打开桌面应用
npm run dev          # Rust 桌面开发模式，使用编译后的内置界面
npm test             # Rust 核心及进程生命周期测试
npm run build        # 单独重新编译界面
```

旧网页版留作开发兼容入口：`npm run web:dev` / `npm run web:start`，桌面应用不调用它们。

## 代码结构

- `src-tauri/src/core.rs`：Rust SQLite、音频校验、实验队列、取消、评分与导出。
- `src-tauri/src/models.rs`：应用自有的模型子进程、超时和退出回收。
- `src-tauri/src/lib.rs`：窗口、原生保存对话框、数据迁移和 IPC 命令。
- `frontend/`：编译后嵌入窗口的界面，不需要 Node 或 Vite 服务。
- `model_bridge/worker.py`：stdin/stdout JSONL 推理协议，无 HTTP。
- `model_bridge/inference.py`：真实 Qwen MLX / F5 MPS 推理。
- `scripts/prepare-desktop.py`：将可迁移 Python 环境和 FFmpeg 依赖复制进应用。

## 模型来源

- [Qwen3-TTS](https://github.com/QwenLM/Qwen3-TTS) / [MLX Audio](https://github.com/Blaizzy/mlx-audio)，使用支持克隆的 Base 4bit 权重，分别为 [0.6B](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit) 和 [1.7B](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit)。
- [F5-TTS](https://github.com/SWivid/F5-TTS)：代码 MIT，官方预训练权重 CC-BY-NC-4.0；Qwen Base 权重为 Apache-2.0。

桌面框架使用 [Tauri 2](https://v2.tauri.app/)。当前构建面向 Apple Silicon / macOS 14 及以上；未对其他 Mac 型号或 Windows 做发布验证。
