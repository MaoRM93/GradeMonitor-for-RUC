# GradeMonitor iOS 安装与验收说明

本版本以 iPhone 独立运行、免费 Apple ID 自签（7 天有效）为目标，支持前台自动检查、回到前台补查已到期项目、本地通知、成绩/排名/课表/培养方案等现有业务。不包含后台常驻监控、后台轮询或应用内自动安装更新。

## 一、在 Mac 上用 Xcode 安装（推荐）

1. 打开 `frontend/ios/Runner.xcworkspace`（不要只打开 `Runner.xcodeproj`）。
2. 选择左侧 `Runner` target → `Signing & Capabilities`：
   - 勾选 `Automatically manage signing`；
   - 选择你的个人 `Personal Team`（免费 Apple ID 即可）；
   - 把 `Bundle Identifier` 改为全设备唯一且以后保持不变的 ID，例如 `com.yourname.grademonitor`。
3. 用数据线连接 iPhone，在手机上按提示开启“开发者模式”、信任电脑/开发者证书；在 Xcode 顶部选择该 iPhone。
4. `Product → Scheme → Edit Scheme… → Run → Build Configuration` 选择 `Release`，然后点击运行安装。
5. 安装完成后可断开 Mac，在手机桌面打开 GradeMonitor。

后续续签/更新：保持同一个 Apple ID（Team）和同一个 Bundle ID，在 Xcode 中直接覆盖运行安装；**不要先卸载旧 App**，否则应用沙盒里的缓存与设置会被清空。

## 二、可选：生成未签名 IPA（不能直接安装）

已通过 `flutter build ios --release --no-codesign` 生成 `build/ios/iphoneos/Runner.app` 后，在 `frontend` 目录执行：

```sh
set -eu
stage="$(mktemp -d)"
mkdir -p "$stage/Payload"
ditto build/ios/iphoneos/Runner.app "$stage/Payload/Runner.app"
ditto -c -k --keepParent "$stage/Payload" "$stage/GradeMonitor-unsigned.ipa"
unzip -tq "$stage/GradeMonitor-unsigned.ipa"
cp "$stage/GradeMonitor-unsigned.ipa" build/ios/
```

产物为 `frontend/build/ios/GradeMonitor-unsigned.ipa`，需要自行使用证书/AltStore/SideStore 等工具签名后才能安装。

## 三、真机验收清单（约 10～15 分钟）

| 步骤 | 操作 | 通过标准 |
| --- | --- | --- |
| 1 | 冷启动，完成引导与真实账号登录；查看一门已知成绩、排名/无排名提示与核心绩，手动刷新一次 | 数据正确、页面可滚动、键盘不遮挡按钮 |
| 2 | 进入设置 → 自动检测，开启成绩/排名监控（可选当前有效时段与最短间隔、暂关安全模式）；进入通知页开启通知权限并点“发送一条测试通知”；杀掉 App 再打开 | 能收到本地测试通知；重开后登录态、设置与历史仍在 |
| 3 | 快速切出再返回两次；锁屏超过一个监控间隔后返回 | 快速切换不产生额外自动请求；超期返回每个到期项目最多补查一次（可看脱敏日志/最近检查时间，无需等学校出新成绩） |
| 4 | 断网后手动刷新；恢复网络后再刷新；打开课表与一份培养方案 PDF | 断网提示失败且旧成绩仍在；联网恢复成功；PDF 通过系统 Quick Look 正常预览 |
| 5 | 退出登录并重启 App | 旧账号内容不再显示，也不会自动登录 |

反馈问题时只需提供：步骤编号、iOS 版本、现象、脱敏错误码；不要发送密码、Cookie、验证码、学号或完整成绩截图。
