# VoiceShow 1.0（构建 1）音色许可核对

本次核对覆盖 Mac App Store 版 `com.shengsheng.voiceshow` 的离线配音功能。应用提供文字输入、预置音色合成、片段重做和 WAV 导出。未提供声音克隆、真人录音导入或在线语音服务。

## 核对结果

Qwen 官方将这九种音色作为 Qwen3-TTS 开源发布的一部分，原始模型及打包使用的 MLX 版本均标注 Apache 2.0。依据现有公开许可，VoiceShow 可以在履行许可条件的前提下随应用分发该模型和内置音色。未查到针对此用法另行购买音色授权的规定。

| 核对项 | 依据 |
| --- | --- |
| 音色的开源范围 | [Qwen 团队发布公告](https://qwen.ai/blog?id=qwen3tts-0115) 中的 Timbre List 明确列出本次开源的九种音色。[阿里云发布说明](https://www.alibabacloud.com/blog/602826) 将九种音色列为 0.6B CustomVoice 的功能。 |
| 原始权重与语音分词器 | [Qwen 官方模型卡](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-CustomVoice) 列出支持的说话人。[语音分词器](https://huggingface.co/Qwen/Qwen3-TTS-Tokenizer-12Hz) 和模型均采用 Apache 2.0，亦见[技术报告](https://arxiv.org/pdf/2601.15621)。 |
| 实际分发的权重 | [mlx-community 4 位版本](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit/tree/08c72cad5e2fd0f41730c8bd1f28149585e46361) 同样标注 Apache 2.0。校验基准见 [assets.sha256](../assets.sha256)。 |
| 许可条件 | [Apache 2.0 第 2、4 条](https://www.apache.org/licenses/LICENSE-2.0) 授予附条件的复制、改编和分发许可。包内保留原样模型、许可和归属说明。入口为应用左下角的“本机离线”，具体见 [NOTICES.md](../NOTICES.md)。 |
| Apple 申报 | [App 信息中的内容版权栏](https://developer.apple.com/cn/help/app-store-connect/reference/app-information/app-information/) 和 [App 审核指南 5.2.1](https://developer.apple.com/app-store/review/guidelines/#intellectual-property) 接受有效使用许可。申报采用“包含第三方内容并有必要权利”，依据为上述许可。 |

## 安装包核验

从签名导出的 VoiceShow.pkg 解包核对了六份模型资源和 Metal 库的 SHA-256。许可说明及隐私清单与工程文件逐字节一致。模型配置中的音色名单与官方 0.6B 模型卡逐一相符，包括 Vivian、Serena、Uncle Fu、Dylan、Eric、Ryan、Aiden、Ono Anna 和 Sohee。安装包未内置单独的示例录音。

## 适用范围

上述核对针对该版本分发预置模型和调用内置合成功能。Apache 2.0 第 7 条不提供不侵权担保。尚未查到官方逐一披露音色录制来源或所有下游商用场景的单独授权。[项目讨论 #397](https://github.com/QwenLM/Qwen3-TTS/discussions/397) 中的社区答复不代表 Qwen 团队。使用者仍需确保文稿、生成声音的使用方式和发布场景合法，尤其应避免冒充真人或暗示代言。
