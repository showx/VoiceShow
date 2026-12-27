# VoiceShow Retake · Vivian 单句重录

[打开单句重录应用](../dist/VoiceShow%20Retake.app) · [原声和三个候选](../dist/retake-results/index.html) · [29 秒连听](../dist/retake-results/comparison.wav) · [推荐版整篇 WAV](../dist/retake-results/take-42.wav)

## 结果

只重做了《最后一班渡船》第 6 段末尾的第 24 句。它和前一句原先属于同一次模型生成。新录时仅把中间一句交给 Vivian，文案维持不变。

> 可这条河真的有那么多鱼吗？
>
> **我记得最清楚的，分明是玻璃上自己的倒影。**
>
> 缆绳松开了，脚下的木板轻轻震了一下。

**推荐种子 42。** 在前后三句连听时，“分明”的起音比原先清楚，重录句稍亮，收尾较轻。前后仍听起来像同一个人，两个拼接点没有听到断字或爆音。“缆绳松开了”的语速变慢和起调变化在原片里就存在。种子 137 读得更紧，2026 的句尾拉得更长。以上是选段试听的判断。

| 三句连听 | 替换范围时长 | 与原句相似度 | 与前句相似度 | 与后句相似度 | 后文时间变化 |
| --- | ---: | ---: | ---: | ---: | ---: |
| [原声](../dist/retake-results/context-original.wav) | 5.004 秒 | — | 0.9833 | 0.9894 | — |
| [种子 42](../dist/retake-results/context-42.wav) | 5.004 秒 | 0.9924 | 0.9848 | 0.9869 | 0 |
| [种子 137](../dist/retake-results/context-137.wav) | 4.354 秒 | 0.9925 | 0.9830 | 0.9868 | 提前 0.65 秒 |
| [种子 2026](../dist/retake-results/context-2026.wav) | 5.674 秒 | 0.9923 | 0.9837 | 0.9881 | 推后 0.67 秒 |

三个候选在九种预置声音中都最接近 Vivian。使用本地 Qwen3-TTS Base 的 ECAPA-TDNN 说话人编码器，对拆出的实际语句去除边缘静音并保留最多 120 毫秒余量，计算余弦相似度。分数为同系列模型的相对比较，不代表人耳听感百分比。前后句的相似度有小幅变化，无法据此区分哪个候选最自然。

## 如何确认只改了一句

- 以[上次两句一组的长文成品](../dist/long-results/vivian.wav)为原片，固定 24 kHz、16 位单声道 WAV。用本地听写时间和逐帧能量核对组内的句间停顿，在中间的低电平位置取切点。组与组之间直接使用原来的拼接记录。
- 目标区间为 01:50.397 至 01:55.402，采样区间为 [2649539, 2769637)。每个候选都由一次独立的目标句推理生成。前 2,649,539 个和后 2,968,053 个采样均逐个相同。三个版本合成时都没有对前后句做音量调整、重采样或重新推理。
- 保留新句的原始语速，参考原句和相邻两句的有效帧 RMS 调整本句音量，限制增益和峰值。用 10 毫秒帧估计活动区间，仅在留白处做最多 12 毫秒淡入淡出。发声长度差在 180 毫秒以内且两端余量充足时，将差值分配到本句前后留白中。否则，让后文整体平移，避免硬压语速或截字。
- 42 版两个接缝前后的停顿约为 0.97 和 0.87 秒，原声约为 0.96 和 0.86 秒。两处切点相邻采样的跳差均为零。整篇长度保留在 239.070 秒。离线听写在两个接缝前后各三个字内均无新增错误。三句听写中，未改的“脚下”偶尔被写成“桥下”或“瞧下”。该处 PCM 完全相同，听写会受上下文影响。
- 本机 M5 Pro、macOS 26.4.1 的命令行首个候选用时 3.76 秒，后两个复用模型分别用时 0.79 和 1.08 秒。图形窗口生成 42 版用时 1.16 秒，整篇 WAV 与命令行的 42 版逐字节相同。用时包含单句合成及新 WAV 写入，不含进程启动和外部分析。

[每次推理记录](../dist/retake-results/report.json) · [采样校验](../dist/retake-results/audit.json) · [声音匹配](../dist/retake-results/identity.json) · [听写与接缝](../dist/retake-results/speech.json)

## 试用与限制

独立应用默认选中第 24 句，可在本篇 48 句中切换，修改单句文稿或更换种子后点击“重新生成本句”。每次从原片开始，只保留最近一次窗口替换版。要保留自己的结果，点击替换行的文件夹图标后另存 WAV。窗口的“带上下文”模式前后各播放 5 秒，网页则各取相邻完整一句。

本轮实际合成测试仅覆盖第 24 句。所有 48 个区间另用其自身已有录音回填，验证首尾边界和长度处理。当前使用为这篇固定成品校对的句界，尚未实现任意音频导入、叠加多处修改或多版本撤销。原片随包只读，应用使用独立的 `com.voiceshow.qwen-retake` 沙盒容器，无网络权限。未修改或安装覆盖原版。

## 复现

依赖与 [CustomVoice](../CustomVoice/README.md) 相同，另需保留这次[长文验证](../Longform/README.md)的原片和九音色短句参照。构建会校验原片 SHA-256，避免把已标记句界套用在不同的音频上。`lines.json` 为本次校对的句界，使用 `python3 Retake/checks/marks.py` 可根据校对点和原拼接记录重建。宿主侧评测和网页无需打包进应用。

```bash
cd sandbox-poc
./build.sh --retake
node Retake/verify.mjs
../.venv-mlx/bin/python -B Retake/checks/audio.py dist/retake-results
../.venv-mlx/bin/python -B Retake/identity.py dist/retake-results
xcrun swift Retake/checks/speech.swift dist/retake-results
python3 Retake/listen.py
open dist/retake-results/index.html
```
