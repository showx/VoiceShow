# Vivian 长文分段实测 · 最后一班渡船

[四版逐段对照](../dist/long-results/index.html) · [完整成品](../dist/long-results/vivian.wav) · [原稿](essay.txt) · [独立长文验证版](../dist/VoiceShow%20Longform.app)

**这篇约四分钟的中文旁白，推荐两句一组，分开控制段内和换段停顿。** 抽听开头、河心一段和尾声，声音听起来像同一个人在讲故事。两句一组比逐句生成少了 24 个接缝。停顿调整后，句子接得更紧，换段仍留有呼吸的空间。少数句子的重音和起调会重新开始，连续性还有改进余地。

## 先听这几处

- [开头、中段和结尾连听，约 31 秒](../dist/long-results/early-middle-late.wav)。取成品第 1、13、24 组，依次对应第 1、7、12 段。三段节选之间加了 0.6 秒空白。
- [两处接缝对照，约 38 秒](../dist/long-results/joins-ab.wav)。每处先放直拼、再放调整版。第一处是第 9 段孩子提问接第 10 段父亲的反应。第二处是第 2 段“最早的那一班”接“冬天风大”。对照只在节选外缘淡入淡出，接缝本身取自完整音频。
- [成品](../dist/long-results/vivian.wav)约 00:29 的段内停顿由 1.22 秒缩短到 0.65 秒，“冬天风大”接得更紧。约 01:55 的第 6 → 7 段，听得出“缆绳松开了”起调和速度改变。约 02:53 的第 9 → 10 段，停顿从 1.23 秒缩短到 0.94 秒，问句后仍有等人回答的感觉。

## 实测数据

本机 Apple M5 Pro，macOS 26.4.1，Qwen3-TTS 0.6B CustomVoice 4bit，Vivian 普通话，种子 42。原创文稿共 12 段、48 句，去掉换行后含标点 920 字，去掉标点后 824 字。应用的编辑计数包含段间的 22 个换行。所有片段在一个原生沙盒进程内依次合成，重用同一套权重，每片重新初始化生成状态。两种切法都逐字还原原稿并保留段落顺序，均无超时重新切分。

| 比较 | 两句一组 | 逐句生成 |
| --- | ---: | ---: |
| 原始片段数 | 24 | 48 |
| 接缝总数 | 23 | 47 |
| 最接近 Vivian 的片段 | 24 / 24 | 48 / 48 |
| 第一片与最后一片余弦相似度 | 0.9939 | 0.9903 |
| 相邻片段平均相似度 | 0.9928 | 0.9888 |
| 前四段与后四段交叉配对平均相似度 | 0.9926 | 0.9892 |
| 直接拼接 | [246.64 秒](../dist/long-results/vivian.raw.wav) | [250.72 秒](../dist/long-results/single.raw.wav) |
| 调整停顿和音量后 | [239.07 秒](../dist/long-results/vivian.wav) | [236.91 秒](../dist/long-results/single.wav) |
| 片段生成用时合计 | 47.44 秒 | 47.35 秒 |

以之前九音色验证中的 72 条短句为参照，每个音色 8 条，均与长文片段使用不同文案。对每个原始片段独立提取说话人向量，再与各音色的平均向量比较。两句一组时，前、中、后三部分与 Vivian 参考向量的平均相似度依次为 **0.99550、0.99556、0.99555**。本篇没有看到随时间累积的音色漂移。使用同系列 Base 的 ECAPA-TDNN 编码器，余弦值会受片段长度和内容影响，不能当作百分制听感评分。测试只覆盖一篇文稿、一种声音和一个种子。用时不含启动、拼接和外部分析，逐句组复用已经载入的模型。

### 两句一组的接缝

| 指标 | 直接拼接 | 调整后 |
| --- | ---: | ---: |
| 12 处段内拼接停顿均值 | 1.03 秒 | 0.59 秒 |
| 11 处段落间停顿均值 | 0.99 秒 | 0.85 秒 |
| 相邻片段有效帧平均电平差 | 0.93 dB | 0.04 dB |

停顿按首尾有效帧估算，未统计同一片内由模型自然读出的句间停顿。每 10 毫秒测量帧能量，阈值取各片第 90 百分位以下 30 dB，最低为 −70 dBFS。保留发声前最多 160 毫秒和发声后最多 190 毫秒的余量。段内接缝目标为 0.48 至 0.65 秒，段间为 0.80 至 0.95 秒，保留一部分原始节奏变化。对各片有效帧 RMS 作有限增益调整，限制峰值，在低电平边缘作最多 12 毫秒的淡入淡出。没有变速、改调或叠加两段人声。有效帧 RMS 不能完全反映听感音量。

逐样本核对四个文件，直拼版完全保留相应原始 PCM。两种调整版均保留了所有检测出的有效帧，连接处与零电平之间的采样跳差均为零。图形窗口生成的两版 WAV 与两句一组的命令行结果逐字节相同。验证中发现一次读取分段 WAV 会漏掉不满整块的尾部采样，已改用 RIFF 数据块长度和预期采样数双重检查，并重新跑完测试。

### 读音和语气

系统简体中文离线听写对比原稿，成品共 11 个字符替换，未发现插字或缺字。在 23 个接缝两侧各三个字的范围内，相对于单独听写原始片段，没有新增差异。差异里有“她／他”“阶／街”等同音字，听写结果无法直接判定读错。第 6 段“分明”的起音在[两句一组](../dist/long-results/grouped-12.wav)里有些含混，[逐句读这一句](../dist/long-results/single-24.wav)更清楚。建议长文默认按相邻整句组合，遇到类似情况单独复核该句。以上听感来自选段抽听，未做多人盲听。

[生成及采样记录](../dist/long-results/report.json) · [音色分析](../dist/long-results/identity.json) · [接缝时间和电平](../dist/long-results/timing.json) · [离线听写差异](../dist/long-results/speech.json)

## 试用和复现

在[试听页](../dist/long-results/index.html)点“听衔接”，再切换上方的四种版本，便可重听同一位置。原生应用支持编辑文稿、停止生成、整篇播放、段落定位、切换直拼和自然衔接、在访达中显示 WAV。只保留最近一次窗口生成的文件，重新生成前请复制需要留存的版本。窗口使用两句一组，换行强制分段，每组不超过 46 字。超长单句优先取中部标点，缺乏标点时可能在词中间切开。最多 2000 字和 128 组，建议输入有标点的中文。

应用标识为 `com.voiceshow.qwen-longform`，本地临时签名，仅有 App Sandbox 权限。分段、合成和四个完整音频的拼接都在 Swift、MLX C++ 和 AVFoundation 应用内完成。Node.js、Python 和系统听写只用于宿主机复核及制作试听页。构建环境及本地权重见 [CustomVoice 验证说明](../CustomVoice/README.md)。评测脚本还需已有的九音色对照目录、本地 Base 编码器和已安装的简体中文听写资源。

```bash
cd sandbox-poc
./build.sh --longform
node Longform/verify.mjs
../.venv-mlx/bin/python -B Longform/checks/audio.py dist/long-results
../.venv-mlx/bin/python -B Longform/identity.py dist/long-results
xcrun swift Longform/checks/speech.swift dist/long-results
python3 Longform/listen.py
xcrun swiftc Longform/Segment.swift Longform/Assembly.swift Longform/checks/segments.swift -o .build/segments
.build/segments
open dist/long-results/index.html
```
