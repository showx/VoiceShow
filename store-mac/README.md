# VoiceShow - 本地配音

独立 macOS 商店工程，对应 [App Store Connect 中的 VoiceShow 1.0](https://appstoreconnect.apple.com/apps/6852529789/distribution/macos/version/inflight)。Bundle ID 为 `com.shengsheng.voiceshow`，最低系统 macOS 26.2，仅支持 Apple 芯片。原桌面版为 `com.voiceshow.desktop`。两者不共享容器。

## 构建和测试

在本目录运行下列命令。需要 Xcode 26.6、XcodeGen、原生 MLX 0.32.4 库，以及 [CustomVoice 固定模型快照](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit/tree/08c72cad5e2fd0f41730c8bd1f28149585e46361)。

```sh
./archive.sh
./smoke.sh
```

`prepare.sh` 默认使用 `../sandbox-poc/.build/custom` 和 `../.venv-mlx/lib/python3.11/site-packages/mlx`。可用绝对路径设置 `QWEN_MODEL_DIR` 与 `MLX_ROOT`。构建前校验资源散列。运行时无需 Python、网络、麦克风或外部模型目录。共享的 C++ 推理、分词、音色和分段源码均在 `../sandbox-poc`，保留这个目录以便复现。

首次归档位于 `dist/VoiceShow.xcarchive`。后续归档使用带时间戳的新路径，可用 `BUILD_NUMBER` 指定新的构建号。测试其他归档时，用 `ARCHIVE_PATH` 设置其路径。测试程序独立签名，使用归档的库和权重，检验分段、九种音色、局部重做、取消、WAV 采样及拼接。

## 分发

`dist/VoiceShow.app` 是本机界面验证用副本，标识以 `.localpreview` 结尾，采用临时签名和 App Sandbox。因临时签名没有团队标识，这个副本未启用 Hardened Runtime。归档启用了 Hardened Runtime，上传前需要以开发团队证书为应用及原生库重新签名。

Xcode 的 Apple Accounts 需要有该团队的分发权限。要先尝试签名导出，可在本目录运行下列命令。它只导出，不执行上传。导出和上传时使用标准文件权限。若使用 `umask 077`，签名步骤创建的 `embedded.provisionprofile` 可能只允许 root 读取，导致 Apple 校验报错 90255。

```sh
(umask 022 && xcodebuild -exportArchive -allowProvisioningUpdates \
  -archivePath "$PWD/dist/VoiceShow.xcarchive" \
  -exportOptionsPlist ExportOptions.plist -exportPath "$PWD/dist/Export")
```

在 Xcode Organizer 使用 Distribute App → App Store Connect 上传选定归档，核对版本和构建号。等待 Apple 处理完成后再在 1.0 的版本页选取构建。不要上传本机验证副本。审核时无需登录，请在提供真实联系人后保存审核备注，复查“需要登录”已取消。商店描述及备注保存在 [Metadata/zh-Hans.json](Metadata/zh-Hans.json)，不保存私人联系资料。

[隐私政策](https://github.com/showx/VoiceShow/blob/mac-support/PRIVACY.md) 和 [技术支持](https://github.com/showx/VoiceShow/blob/mac-support/SUPPORT.md) 独立发布在 mac-support 分支，本地副本位于 Pages。第三方许可由应用内“本机离线”入口展示。九种预置音色的来源和分发许可依据见[音色许可核对记录](Metadata/content-rights.md)。
