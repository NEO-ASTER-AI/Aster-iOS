# Aster iOS

Aster 的原生 iOS 客户端，使用 SwiftUI、URLSession、Security 和 Keychain。Server、Desktop、Relay 与共享 Rust 协议保留在 [NEO-ASTER-AI/Aster](https://github.com/NEO-ASTER-AI/Aster)，本仓库不包含 Agent 执行内核。

## 构建

需要 Xcode、XcodeGen 2.49.1 和 iOS 17 或更新版本的运行环境。

```sh
cd apps/ios
xcodegen generate
xcodebuild -project Aster.xcodeproj -scheme Aster \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

原生工程位于 `apps/ios`，包含 SwiftUI 界面、XCTest、深链配对和隔离模拟器脚本。签名与设备归档见 [SIGNING](docs/SIGNING.md)。

## 测试

完整联调需要先从主仓构建 macOS 测试 Server：

```sh
git clone https://github.com/NEO-ASTER-AI/Aster .aster-core
cargo build --manifest-path .aster-core/Cargo.toml --locked -p aster-server
mkdir -p target/debug
cp .aster-core/target/debug/aster-server target/debug/aster-server
python3 tests/mobile_fixture.py ios
```

`apps/ios/integration.sh` 创建并清理独立模拟器，执行深链、明暗外观、会话、审批与终端 XCTest。该脚本要求隔离 CI 环境，不应在个人开发机上假定可用状态。
