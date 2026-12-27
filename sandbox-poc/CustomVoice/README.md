# VoiceShow CustomVoice · 沙盒音色对比

[打开验证版](../dist/VoiceShow%20CustomVoice.app) · [试听对照表](../dist/custom-results/index.html) · [Vivian 连读四段](../dist/custom-results/vivian-four.wav) · [九种声音读同一句](../dist/custom-results/nine-voices.wav)

## 实测结论

在本轮中文短句中，指定音色后，跨文案的说话人特征比 Base 更稳定。**建议先试 Vivian 配普通话旁白。** 她在四段文案上的一致性最高，两组种子的系统听写也与文案吻合。**九种声音均可在一次运行中切换。** 切回同一音色、同一文案和种子时，10 次复测的 PCM 与原样本全部相同。

2026-12-26 在 Apple M5 Pro、64 GB 内存、macOS 26.4.1 上运行 0.6B CustomVoice 4bit。独立应用约 1.8 GiB。完整权重与固定版本的 SHA-256 一致。以下为固定种子、分别配对后合并两组的余弦相似度，越高表示编码器认为越相近。

| 比较 | 配对数 | 平均值 | 最小值至最大值 |
| --- | ---: | ---: | ---: |
| 同一预置音色，换文案 | 108 | 0.9853 | 0.9472 至 0.9944 |
| 同一文案，换预置音色 | 288 | 0.9476 | 0.8830 至 0.9849 |
| Base 不指定音色，换文案 | 12 | 0.9306 | 0.8880 至 0.9675 |

同一音色更换文案时，Vivian 的均值为 0.9922，Serena 为 0.9891，Ryan 为 0.9759。不同音色中，Vivian 与 Sohee 读同一句最接近，均值为 0.9795。组间分数有重叠，不能用一个固定分数判断是不是同一音色。

| 排除当前文案后，用其余三段作参照 | 正确匹配 | 备注 |
| --- | ---: | --- |
| 合并两组种子 | 72 / 72 | 九选一，每种音色六个参照片段 |
| 只用种子 42 | 36 / 36 | 九选一，每种音色三个参照片段 |
| 只用种子 137 | 35 / 36 | Ryan 的第三段与 Ono Anna 更接近，差值 0.00047 |
| 仅看相同普通话语言标记的七种声音 | 56 / 56 | 排除 Dylan、Eric，合并两组种子 |

**需复听的例外**

[Ryan 的第三段，种子 137](../dist/custom-results/Ryan-3-137.wav) 长 18.56 秒，系统到 9.18 秒才识别出第一段文字。改用[种子 42](../dist/custom-results/Ryan-3-42.wav) 后，同一句的音频长 5.44 秒。在新进程里先生成异常样本，仍得到[完全相同的 PCM](../dist/custom-results/recheck.json)，因此不能把这次异常归因于前一个音色。建议保留试听和换种子重新生成的功能。

系统简体中文[离线听写](../dist/custom-results/transcripts.json)中，部分方言和跨语言样本与原稿有出入。例如 [Sohee 第一段](../dist/custom-results/Sohee-1-42.wav) 和 [Ono Anna 第一段](../dist/custom-results/Ono_Anna-1-42.wav) 的开头均需复听。自动听写也受口音、数字写法和儿化影响，不能据此断定模型读错。这些样本均保留在统计中。

共生成 570.64 秒音频，应用内合成耗时合计 92.22 秒。首条 6.88 秒，生成用时 4.05 秒。后 85 条复用权重，生成用时中位数 0.98 秒，音频时长中位数 6.32 秒。用时从处理文案到写完 WAV，不含启动、签名检查或外部分析。MLX 活跃缓冲峰值最高 4.44 GiB，出现在上述 Ryan 长样本，不等同于整个进程的内存占用。

图形窗口实测先用第一段对比九种音色，再让 Vivian 试读全部四段。循环列表里保留的 12 个 WAV 均与对应命令行样本逐字节相同。

[中文生成记录](../dist/custom-results/report.json) · [外语生成记录](../dist/custom-results/languages/report.json) · [逐对分值与匹配结果](../dist/custom-results/voices.json) · [Base 对照](../dist/custom-results/base/voices.json)

## 试用

- 选择音色后点“试读 4 段示例”，可听同一声音读旁白、教程、对话和播报。编辑区的原稿会保留。
- 输入一两句中文，点“对比全部音色”即可用同一文案、同一种子依次生成九条 WAV。点击播放键切换，点击文件夹可在访达中找到 WAV。列表从最新结果开始排列。
- 单条最多 24 秒。中文、日语和韩语输入上限为 50 个字符，英文为 150 个字符。窗口内保留最近 12 条试听，文件循环覆盖，需保留时请另行复制。
- 种子 42 和 137 用于复现不同的随机采样。语言菜单指定朗读语言。选择中文时，Dylan 和 Eric 会按模型设置使用北京话和四川话。音色名称下方标的是常用语言或方言。
- [试听对照表](../dist/custom-results/index.html) 和测试音频位于同一目录。在浏览器中打开，点行名听同一音色的四段示例，点列名听全部九种音色。最后一行是没有指定说话人的 Base 对照，不参与九音色连播。自动听写可能有误，尤其是方言、儿化和数字。

## 验证方法

同一进程顺序生成 86 条 WAV，除第一条外均复用常驻权重。每条独立初始化生成缓存和随机种子。测试检查模型信息、音色和语言 ID、沙盒权限、越界文件访问拒绝、输出目录、PCM 格式和能量。不存在的说话人必须报错。所有样音均为 24 kHz 单声道 16 位 WAV。

- 中文主测试覆盖 9 个音色、4 段文案、2 个种子，共 72 条。固定种子后，同音色换文案共有 108 对，同文案换音色共有 288 对。另对 7 个共享同一中文语言 ID 的预置声音独立统计，排除两个方言标记带来的影响。
- 首轮 9 条后立即切回 Vivian。在中文主测试后分别用 Ryan、Aiden 读英语，Ono Anna 读日语，Sohee 读韩语。最后以相反顺序重跑所有音色的第一段中文，种子为 42。共 10 条复测逐一对比原始 PCM 的 SHA-256，重复项和外语样音不计入 72 条的相似度分析。
- 另用单独应用标识运行 Base。文案和种子相同，省略音色标记，共 8 条。它作为未指定说话人的参照，不代表某个固定人物。
- 在宿主机离线使用 Qwen3-TTS Base 的 ECAPA-TDNN 说话人编码器，计算归一化向量的余弦相似度。每条测试样音与各音色其余三段文案的平均向量比较，选择最接近的一种。测试句在全部候选音色和两个种子中均排除。编码器与生成模型同系列，数值适合本批相对比较，不能解读为百分制、身份验证或人耳盲听结果。

## 复现

需要 Apple Silicon、macOS 26.2+ 及与 [Base 验证版](../README.md) 相同的本地 MLX 原生库和 Xcode。从仓库根目录进入 `sandbox-poc`。权重已经就绪时可跳过下载。另一台机器可使用以下命令取得 [固定快照](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit/tree/08c72cad5e2fd0f41730c8bd1f28149585e46361)。

```bash
cd sandbox-poc
../.venv-mlx/bin/hf download mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit \
  config.json model.safetensors vocab.json merges.txt \
  speech_tokenizer/config.json speech_tokenizer/model.safetensors \
  --revision 08c72cad5e2fd0f41730c8bd1f28149585e46361 --local-dir .build/custom
```

在 `sandbox-poc` 下执行。可以用 `QWEN_MODEL_DIR` 单独为相应的构建命令指定模型目录，构建会校验打包的六个模型文件。相似度分析需要本机的 Python 环境、`mlx-audio==0.6.4` 及 Base 权重，可在 `compare_voices.py` 命令末尾添加 `--base "dist/VoiceShow Probe.app/Contents/Resources/model"` 复用原验证版的模型。

```bash
./build.sh --custom
node CustomVoice/verify.mjs
node CustomVoice/checks/recheck.mjs
../.venv-mlx/bin/python -B compare_voices.py dist/custom-results > dist/custom-results/voices.json

# 可选的独立 Base 对照，需要本地 Base 固定快照
./build.sh --control
node CustomVoice/baseline.mjs
../.venv-mlx/bin/python -B compare_voices.py dist/custom-results/base > dist/custom-results/base/voices.json

# 可选的系统离线听写检查，需要已安装的 zh_CN 听写模型
xcrun swift CustomVoice/checks/transcribe.swift dist/custom-results
xcrun swift CustomVoice/checks/transcribe.swift dist/custom-results/base

python3 CustomVoice/listen.py
open dist/custom-results/index.html
open 'dist/VoiceShow CustomVoice.app'
```

验证版使用独立的 `com.voiceshow.qwen-custom-voice` 沙盒容器，SwiftUI、Swift 分词、MLX C++ / Metal 和 AVFoundation 在应用内运行。Node.js、Python 和系统听写仅用于应用外部验证。本地临时签名仅含 App Sandbox 权限，无网络、麦克风或任意文件读写权限。本次没有接入桌面版、迁移数据、替换已安装程序或提交商店。长文、多设备、声音克隆和正式分发签名不在验证范围内。
