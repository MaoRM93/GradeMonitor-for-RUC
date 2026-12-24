# GradeMonitor iPhone 移植任务书

请直接在现有仓库实施以下方案。一次交付可安装验证的版本、检查结果和简短安装说明。自行完成代码、离线测试、无签名编译及修复，不要每一步都要求用户试机。用户只负责个人签名、真机安装和最后一轮真实账号验收。不得使用真实账号自动登录、向学校发测试请求、上传构建产物或代用户操作 Apple 账户。

## 目标与取舍

- 复用 frontend 下 Flutter 界面和内嵌 Dart 后端。iPhone 独立登录、查成绩和排名、看历史与分析、手动刷新、前台按原设置监控。无需电脑常开、付费会员、新服务器或推送服务。
- 保留当前移动端其它已开放功能，沿用协议同意流程、功能开关、请求频率和隐私规则。优先适配竖屏手机。首次交付以 Mac 上 Xcode Personal Team 直装 Release 为准。另提供可选的未签名 IPA 打包命令，明确需另行签名。无需等待七天验证续签。
- 不做后台常驻、后台轮询、静默推送、自动安装更新、桌面组件或 Android 保活。不要申请额外后台模式、共享钥匙串组或推送 entitlement。设置页说明“仅在前台自动检查，回到前台时补查已到期的项目”。
- 保持现有 Android、Windows、macOS 逻辑。禁止全局替换 Platform.isAndroid。不要重写认证协议、切换状态管理框架、批量升级依赖或修改版本号。不要提交个人 Team、证书、描述文件、账号、真实缓存、密钥或构建产物。

## 1. 先把工程编通

从仓库根记录 git status 和已有改动。以下路径除特别注明均相对 frontend。记录 flutter --version、flutter doctor -v、xcodebuild -version，核对 pubspec.lock 和工程使用的依赖管理器。若当前机器缺 Mac/Xcode，完成其余可执行工作，明确标记未编译。

在临时目录用相同 Flutter SDK 执行 flutter create --platforms=ios --project-name grademonitor --org org.grademonitor <临时目录>/grademonitor，仅移入缺失的 ios/ 工程及必要元数据。已有 ios/ 则增量修改。不要在仓库根重建项目。核对 lib/main.dart、Runner、插件注册、图标、显示名 GradeMonitor、版本继承和各配置的部署目标。最低系统版本取当前 SDK、插件和所用原生 API 共同支持的最低值。Bundle ID 提供可改的默认值，签名团队留空。沿用模板的 AppDelegate 或 UIScene 生命周期，确保自定义通道注册在 Dart 首次调用之前。

执行 flutter pub get 和 flutter build ios --release --no-codesign，先解决 iOS 插件、原生依赖、资源与链接错误。检查桌面专用 FFI 库是否存在顶层加载。不要靠删除其它平台依赖解决。首轮产物只用于发现编译问题。

## 2. 打通冷启动、登录与持久化

先查调用链，执行以下检索并逐处分类为移动端共用、平台专属或不支持。特别检查默认 else 路径。

    rg -n 'Platform[.]is|AndroidPlatformService|Process[.]|DynamicLibrary|xdg-open|/tmp|HOME' lib

- lib/core/service/platform_info.dart 已有 isMobilePlatform 和 isCompactLayout，直接复用。openExternalUrl 的 iOS 分支使用现有 url_launcher，限制允许的协议，失败给出提示。lib/backend/local_backend.dart 的打开目录操作在 iOS 隐藏并在后端明确拒绝，不能执行 xdg-open。
- lib/main.dart 在 Flutter binding 初始化后、主题/日志/后端第一次读取之前，等待 iOS 存储就绪。用 path_provider 获取 Application Support 和临时目录，缓存当前启动解析出的路径。检查 backend/storage/cache_storage.dart、core/logger/app_logger.dart、core/service/ui_prefs_service.dart、诊断及主题路径。持久数据与可清理缓存分开，不硬编码容器绝对路径。
- 新增 core/service/ios_platform_service.dart 和 Runner 内 Swift 通道。参考 AndroidPlatformService 的同步读取需求，使用 Security.framework 的通用密码项，按应用 service 和现有 account 键隔离，使用 kSecAttrAccessibleWhenUnlockedThisDeviceOnly。仅预加载本应用需要的项。读不到条目、设备锁定、原生错误必须区分。后两者保留原数据并允许重试。
- 同时改 backend/storage/credentials_storage.dart 的 secureStorageSupported、密码、secret_* 和 backend/auth/session_store.dart 的会话读写、同步删除、异步删除。检查 cache_storage.dart 中缓存密钥的获取与恢复。不要混用开发者签名密钥。任何敏感项都不能明文落盘或写日志。
- 同步接口需要内存镜像时，原生写删按序执行，提供可等待的提交结果。保存登录、切换账号、退出、清除数据在反馈成功前确认持久化完成。失败时回滚或重新读取，阻止旧请求在退出后写回。不要只在 App 退后台时提交。大体积会话若超过实测存储能力，沿用项目已有加密存储机制，密钥留在 Keychain。
- 沿用 backend/service/unified_auth_api.dart 和现有认证流程。沿链核对重定向、Cookie、验证码、失效恢复、首次同意和账号隔离。不得关闭 TLS 校验或全局放开 ATS。认证失败时显示可操作的重新登录提示，避免循环重试。

## 3. 前台监控只保留一套调度决策

检查 lib/main.dart 的 didChangeAppLifecycleState、ScheduleCoordinator.syncAll、_checkAuthRefreshAndReminder，以及 backend/service/monitor_service.dart 和 new_background_scheduler.dart 的实际入口、定时器与任务归属。保留两者各自负责的业务，每项任务只能有一个调度来源。不要新增独立周期轮询。

| 事件 | iOS 行为 |
| --- | --- |
| 冷启动或恢复 | 等存储、同意状态和账号就绪。合并并发恢复事件。复用已有认证刷新，再按项目判断是否到期 |
| 自动检查 | 仅当前台、已启用、认证可用、符合时段和间隔时执行。保留随机间隔、退避和原有首次检查规则 |
| inactive | 暂停发起新自动请求。系统弹窗返回不得触发额外刷新 |
| hidden、paused、detached | 取消或挂起前台定时器。保留用户监控开关和下次到期时间。已发请求可安全收尾，不再串起下一轮 |
| 再次 resumed | 每个到期项目最多补一次，未到期按剩余时间继续。跨过多个周期不追赶。关闭监控后不得自动重启 |
| 手动刷新 | 保留既有手动语义，和相同账号、相同项目的在途请求合并。失败不覆盖旧成绩，不重置为成功 |
| 退出或换号 | 作废旧任务和回调，清除旧账号展示及对应会话 |

不要直接用可能改变用户配置的 stop/start 模拟暂停。检查调度循环在 await 返回后是否重新挂定时器。用可注入时钟和伪请求计数验证，避免真等五分钟。

## 4. 收尾移动端功能

- core/service/notification_service.dart 中初始化、权限、测试通知、实际发送均需 iOS 分支。使用已有 flutter_local_notifications 的 iOS Darwin 配置，用户主动开启时再请求权限。拒绝后仍可查分，提供站内反馈，遵守简洁模式。前台同一事件避免重复横幅。
- 检查设置、首次引导、更新服务、诊断、课表提醒、通知转发和链接。隐藏不适用的保活、开机启动、托盘、自动安装、文件夹入口。iOS 不调用 Android 通道。更新检查不能误选其它平台安装包。
- backend/service/curriculum_service.dart 复用按需下载、校验和缓存逻辑，避免走桌面资源目录。PDF 通过 iOS Quick Look 或已有兼容预览打开。检查文件导入导出、图片及二维码相关入口，按实际用途配置权限描述，不提前请求无关权限。
- 用现有移动页面检查 SafeArea、底部导航、键盘避让、返回手势、长课程名和宽表格。覆盖 375×667 和 393×852 两种逻辑尺寸。不要另做一套 iOS UI。

## 5. 交给用户前由开发者完成

1. 复用 test/mobile_ui_test.dart、grades_layout_test.dart、oobe_widget_test.dart、auth_auto_refresh_test.dart、storage_isolation_test.dart 等现有用例。补最少量离线测试，覆盖上表的请求次数、快速切后台后恢复、退出时旧请求完成、存储写删失败和重启读取。使用假时钟、假通道、已有 fixture。宿主机 Platform.isIOS 不会因修改 Theme 而改变，应注入平台能力验证分支。
2. 仅格式化改动的 Dart 文件。执行 flutter analyze、flutter test 和 git diff --check。事先排除需要外部账号或真实网络的用例并列出。若存在历史失败，用基线对照说明。修复新增问题再复跑。共享平台逻辑有改动时，在工具链可用的情况下执行 flutter build apk --debug。
3. 执行 flutter build ios --simulator --debug，在可用模拟器启动至引导或登录页，检查启动日志、插件注册、布局和空状态。禁止提交真实凭据。再执行 flutter build ios --release --no-codesign，对 build/ios/iphoneos/Runner.app 检查 Info.plist、arm64、图标、资源与无敏感文件。模拟器成功不能代替设备构建。
4. 可选未签名包在 frontend 执行以下命令，使用全新临时目录，避免混入旧文件。此包不能直接安装。

       set -eu
       stage="$(mktemp -d)"
       mkdir -p "$stage/Payload"
       ditto build/ios/iphoneos/Runner.app "$stage/Payload/Runner.app"
       ditto -c -k --keepParent "$stage/Payload" "$stage/GradeMonitor-unsigned.ipa"
       unzip -tq "$stage/GradeMonitor-unsigned.ipa"
       cp "$stage/GradeMonitor-unsigned.ipa" build/ios/

5. 最终报告列出改动文件、命令和真实结果、未验证项、安装步骤、用户需反馈的信息。区分代码完成、无签名编译通过、模拟器启动通过和真机通过。缺少工具链时给出精确报错及剩余命令。不要把未执行项写成通过。

## 6. 用户只做一轮真机验收

在 Mac 用 Xcode 打开 frontend/ios/Runner.xcworkspace。选 Runner target，在 Signing & Capabilities 启用自动签名，选个人 Personal Team，设置唯一且以后保持不变的 Bundle ID。连接并选择 iPhone，按系统提示完成信任及开发者模式设置。在 Edit Scheme → Run → Build Configuration 选 Release，运行安装。断开 Mac 后从桌面打开。续签沿用同一团队和 Bundle ID 覆盖安装，避免先卸载。

| 顺序 | 操作与通过标准 |
| --- | --- |
| 1 | 冷启动，完成引导和真实登录。核对一门已知成绩、排名或无排名提示、核心绩，手动刷新一次。页面可滚动，键盘不挡按钮 |
| 2 | 开启前台监控，选择当前有效时段和最短允许间隔，暂关随机延迟。发送一次本地测试通知。杀掉再打开，检查登录状态、设置和历史保留 |
| 3 | 快速切出返回两次，不重复请求。锁屏超过一个间隔后返回，查看脱敏日志或最近检查时间，每个到期项目只补查一次。无需等待学校出新成绩 |
| 4 | 断网手动刷新，提示失败且旧成绩仍在。联网恢复，顺手打开课表和一份培养方案 PDF |
| 5 | 最后退出登录并重启，确认旧账号内容不再显示，也不会自动登录 |

遇到失败时只需反馈步骤编号、iOS 版本、现象和脱敏错误码。不要发送密码、Cookie、验证码、学号或完整成绩截图。修复后只重测受影响步骤。
