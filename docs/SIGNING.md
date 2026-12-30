# 原生签名与发布前复核

## 证据边界

|目标|开发验证|正式发布条件|
|---|---|---|
|Android|API 35 调试包安装与操作，APK 和 AAB 验签，错误证书及新增未签名内容拒绝|确认组织上传证书、版本号、设备安装和升级|
|OpenHarmony|API 23 未签名 HAP、临时证书链、签名描述文件、完整包验签及损坏检测|测试证书不具备设备或商店授权|
|HarmonyOS|与 OpenHarmony 共用 ArkTS，已提供本地签名命令|商业 SDK 的 release 包、应用证书和批准的发布描述文件|
|iOS|模拟器编译和界面测试分别记录在[验收表](ACCEPTANCE.md)|开发团队、签名身份、Provisioning Profile 和分发资格|
|macOS、Windows|cargo-packager 安装包与平台构建分开检查|组织证书、公证或时间戳和实机安装升级|

生产签名只应在可信的发布机和已审阅的提交上运行。密钥、口令、授权文件和证书签发材料在仓库外保管。签名脚本不会向应用商店发布，也不会修改已有的发布草稿。

## Android

使用 JDK 21、Gradle 9.2.1 和项目所需的 Android 构建工具。测试运行 `python3 scripts/sign_android.py --self-test`。命令生成两天有效的临时测试密钥，在单独的输出目录运行 Release 构建，验证签名后连同临时文件清除。不会复用生产签名参数。

发布机从密钥管理系统向短期构建进程提供 `ASTER_KEYSTORE`、`ASTER_KEY_ALIAS`、`ASTER_STORE_PASSWORD` 和 `ASTER_KEY_PASSWORD`。从独立的组织记录取上传证书 SHA-256，用下面的命令构建。结果在 `apps/android/build/outputs` 的 release 目录。最终以脚本成功退出为准，失败后勿分发构建目录中的文件。

```sh
python3 scripts/sign_android.py --certificate-sha256 "$UPLOAD_CERT_SHA256"
python3 scripts/verify_android.py "$APK" "$AAB" "$UPLOAD_CERT_SHA256"
```

[apksigner](https://developer.android.com/tools/apksigner) 使用的 apksig 库直接验证 APK 的 v2 或 v3 签名和证书。JDK 读取 AAB 的全部有效载荷，要求每一项均由相同的证书签名。指定 `--negative-tests` 可对临时副本追加未签名内容并检查错误证书。这里核验本地构建时的上传身份。使用 [Play App Signing](https://developer.android.com/studio/publish/app-signing) 时，商店交付给设备的包可以使用另一张应用签名证书，首次上线和升级仍需独立验证。

## HAP

`python3 scripts/open-harmony.py` 在临时工作目录生成 OpenHarmony HAP 并调用 [SDK 官方签名工具](https://github.com/openharmony/developtools_hapsigner/blob/master/README.md) 做一次签名和验签。用于测试的根证书、两条签名证书链、调试描述文件以及已签名包均在临时目录中清除。测试描述文件无设备授权。CI 只保留未签名包。

如已有自行构建的 OpenHarmony 调试包，可单独运行测试。正式签名需要受信任的 SDK、与发行包匹配的已签名发布描述文件、叶证书在前的 PEM 证书链和本机密钥库。使用 SDK 的交互式口令输入，不在命令行传递口令。

```sh
python3 scripts/hap_sign.py --self-test --tool "$HAP_SIGN_TOOL" --source "$DEBUG_HAP"
python3 scripts/hap_sign.py --tool "$HAP_SIGN_TOOL" --source "$RELEASE_HAP" \
  --profile "$PROFILE" --chain "$APP_CHAIN" --keystore "$KEYSTORE" \
  --alias "$APP_KEY_ALIAS" --out "$NEW_SIGNED_HAP"
```

脚本检查包名、版本、授权有效期、普通权限级别和证书匹配。签名后重新验签并比对嵌入的证书链、描述文件和原始内容。仅接受新的输出路径。使用商用 SDK 时应先核对该版本支持交互式口令参数、目标 API、算法和描述文件格式。平台的授权链与应用市场校验仍由所属平台负责。

## iOS 设备归档和 TestFlight 准备

在装有 Xcode 与 XcodeGen 的 Mac 上执行。首次命令仅构建设备版 Release 归档，核对平台、架构、包名、版本和构建号，结束即清除。正式命令使用已安装的 App Store 描述文件和本机钥匙串内的 Apple Distribution 身份。导出路径必须尚不存在。

```sh
python3 scripts/ios_archive.py --unsigned-check
python3 scripts/ios_archive.py --team "$TEAM_ID" --profile "$APP_STORE_PROFILE" \
  --certificate-sha256 "$DISTRIBUTION_CERT_SHA256" --build "$BUILD_NUMBER" --out dist/ios-release
```

工具检查[描述文件](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)中的团队、显式应用 ID、证书、签发及过期时间和设备限制。构建时使用手动签名，不自动注册设备。导出后重新检查 IPA 的 app 和签名证书。成功后保留 xcarchive 和 IPA，供受权发布人员按 [Apple 上传流程](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)交给 App Store Connect，再选择 TestFlight 测试组。脚本不会提交或邀请测试人员。

## macOS 与 Windows

在目标系统安装 Python 3.11+、Rust 目标、cargo-packager 0.11.8 与平台构建工具。在仓库根目录运行。只在本地构造带签名配置的 Packager.toml 副本，临时二进制和包验证通过后才移动到新目录。

```sh
python3 scripts/desktop_sign.py --arch arm64 --identity "$DEVELOPER_ID" --out dist/mac-arm64
python3 scripts/desktop_sign.py --arch x86_64 --identity "$DEVELOPER_ID" \
  --notarize "$NOTARY_PROFILE" --out dist/mac-x64-notarized
python3 scripts/desktop_sign.py --identity "$WINDOWS_THUMBPRINT" \
  --timestamp "$RFC3161_SERVER" --out dist/windows-release
```

macOS 输入完整的 Developer ID Application 名称，签名需要时间戳。工具检查 APP 信息、目标架构、身份和 Hardened Runtime。只有使用 `--notarize` 才会以指定的钥匙串配置提交 APP 和 DMG，执行 [Apple 公证与票据核验](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)。对两种架构分别执行所需模式。

Windows 使用本机证书存储区的指纹选择证书，文件摘要使用 SHA-256，时间戳服务应由证书供应商指定。构建 NSIS 和 MSI 后，用 [Get-AuthenticodeSignature](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/get-authenticodesignature) 检查应用 EXE 和两个安装器的信任状态、签名证书与时间戳。

这三个平台的生产凭据和平台信任仍待发行环境验收。`python3 tests/package_config.py` 只检查配置和元数据拒绝逻辑。
