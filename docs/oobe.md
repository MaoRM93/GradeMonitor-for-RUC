# GradeMonitor OOBE 系统维护文档

## 1. 整体架构

OOBE（Out-of-Box Experience）采用**配置驱动、模板复用、状态隔离**的统一架构，首次使用引导、版本更新亮点与全部功能浏览共用同一套引擎：

- `OobeConfigRepository`：读取并校验本地 JSON 配置，记录问题并安全回退异常条目。
- `OobeFlowResolver`：按运行模式、平台、工作模式、Feature Gate、版本号与修订号计算页面序列（测试与正式共用筛选逻辑）。
- `OobeSession` / `OobeActionRegistry`：维护当前预览会话状态与白名单动作分发，绝不执行任意脚本或真实系统写入。
- `OobeStateStorage`：未来正式上线使用的持久化接口（`onboardingCompleted`、`lastSeenVersion`、`seenFeatures`、`seenFeatureRevisions`、`dismissedReleases`），测试模式不写入。
- `OobeTestController`：控制 `flag-oobe-test` 与瞬时“立即预览”开关，保证测试会话完全在内存中运行并在退出后清理。
- 通用模板（`WelcomeTemplate`、`FeatureTemplate`、`InteractiveTemplate`、`SummaryTemplate`）+ 预览组件库（`OobePreviewStage`）。

---

## 2. 配置文件位置

所有配置文件位于 `frontend/assets/oobe/`，随应用离线打包（已在 `frontend/pubspec.yaml` 注册）：

- [features.json](file:///Users/admin/Developer/Projects/GradeDetector_4/frontend/assets/oobe/features.json)：统一功能介绍库
- [onboarding.json](file:///Users/admin/Developer/Projects/GradeDetector_4/frontend/assets/oobe/onboarding.json)：首次使用流程步骤定义
- [releases.json](file:///Users/admin/Developer/Projects/GradeDetector_4/frontend/assets/oobe/releases.json)：版本更新介绍与跨版本合并配置
- [previews.json](file:///Users/admin/Developer/Projects/GradeDetector_4/frontend/assets/oobe/previews.json)：通用 UI 文案与可复用视觉预览配置

---

## 3. JSON 字段说明

### `features.json` 单条功能

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `id` | `string` | 唯一稳定功能 ID（必填） |
| `revision` | `int` | 内容修订号，自增后已读用户可再次看到更新介绍 |
| `template` | `string` | 模板类型：`welcome` / `feature` / `interactive` / `summary` |
| `title` | `string` | 顶部栏小标题（2~8 汉字） |
| `heading` | `string` | 一级标题（4~16 汉字） |
| `subheading` | `string` | 二级标题（可选） |
| `body` | `string` | 正文（建议 <= 40 汉字，可选） |
| `caption` | `string` | 图注（默认省略） |
| `preview` | `object` | 预览描述（`type`、可选 `ref` 引用 `previews.json`、内联数据） |
| `controls` | `array` | `interactive` 模板控件列表（`switch` / `radio` / `multi` / `segmented` / `color` / `time` / `minutes_input` / `permission`） |
| `primaryButton` / `secondaryButton` | `object` | `{ "label": "...", "action": "..." }` |
| `platforms` | `string[]` | 适用平台：`android` / `macos` / `windows`（空数组表示全平台） |
| `featureGates` | `string[]` | 依赖的 Feature Gate（如 `["Flag-1103"]`） |
| `workModes` | `string[]` | 适用工作模式：`full` / `view` |
| `priority` | `int` | 优先级（降序排列） |
| `enabled` / `visibility` | `bool` / `string` | 是否启用；仅 `visibility == "public"` 对外可见 |

### `releases.json` 单条发布

- `version`（语义版本号）、`enabled`、`title`、`features`（功能 ID 列表）、`featureOverrides`（按 ID 局部覆盖基础功能字段）、`showWelcome`、`showSummary`、`maxFeaturePages`、`welcome`、`summary`、`releaseNotes`。

---

## 4. 可用模板列表

1. `welcome`：品牌/版本欢迎页（应用图标、名称、自动读取真实版本号、标题与操作按钮）。
2. `feature`：标准功能展示页（左侧或上方动态预览 + 标题层级 + 进度与主次按钮）。
3. `interactive`：交互配置页（在测试模式下仅修改内存中的 `OobeTestSessionState`，如开关、分钟输入、主题切换）。
4. `summary`：完成或更新汇总页（自动聚合本次介绍功能列表与可选“查看更新日志”弹窗）。
5. `business`：内置业务步骤适配（仅 `onboarding.json` 的 `privacy` 与 `login` 使用，测试模式下固定走模拟协议与虚构账号）。

---

## 5. 可用预览组件列表

位于 [oobe_previews.dart](file:///Users/admin/Developer/Projects/GradeDetector_4/frontend/lib/views/oobe/previews/oobe_previews.dart) 的 `OobePreviewStage`：

- `app_icon`：真实应用图标轻量展示
- `notification`：模拟系统通知卡片（支持 `ref` 复用 `previews.json`）
- `timetable`：简化周/日课表模拟预览
- `timetable_widget`：4×2 桌面课表动态换课预览
- `grade_card`：模拟成绩与位次变化卡片
- `chart`：模拟绩点趋势图
- `lecture_card`：模拟讲座余位与报名状态卡片
- `appearance`：主题色与深浅色实时局部预览
- `icon` / `image` / `settings` / `feature_grid` / `none`：通用兜底类型（未知类型自动回退为 `icon`）

---

## 6. 可用动作列表

白名单定义在 `OobeActionId`（[oobe_models.dart](file:///Users/admin/Developer/Projects/GradeDetector_4/frontend/lib/views/oobe/models/oobe_models.dart)）：

- `next`、`previous`、`skip`、`finish`、`close`
- `open_feature`、`open_settings`、`open_release_notes`
- `select_theme`、`set_work_mode`、`enable_reminder`、`add_widget`
- `request_notification_permission`、`request_background_permission`

---

## 7. 常见免源码维护操作

- **修改现有文案**：直接修改 `features.json` / `releases.json` / `previews.json` 对应文本字段。
- **新增版本更新介绍**：在 `releases.json` 的 `releases` 数组中追加一条新版本对象，列出新 `features` ID 或增加旧功能的 `revision`。
- **调整首次使用流程**：编辑 `onboarding.json` 的 `pages` 顺序，或调整 `stepConfigs` 中的 `platforms`、`workModes`、`enabled`。
- **新增功能介绍（仅改配置）**：在 `features.json` 添加一项新功能并复用已有预览类型；无需改任何 Dart 代码。

### 完整配置示例：仅通过 JSON 新增一项功能介绍

在 `frontend/assets/oobe/features.json` 的 `features` 数组中添加：

```json
{
  "id": "exam_countdown",
  "revision": 1,
  "template": "feature",
  "title": "考试倒计时",
  "heading": "考期安排，一目了然。",
  "subheading": "自动同步考试时间与考场地点",
  "body": "支持提前提醒，考前不慌乱。",
  "preview": {
    "type": "notification",
    "title": "考试提醒",
    "body": "高等数学期末考试",
    "detail": "09:00  求是楼201"
  },
  "primaryButton": {
    "label": "继续",
    "action": "next"
  },
  "platforms": ["android", "macos", "windows"],
  "priority": 75,
  "enabled": true,
  "visibility": "public"
}
```

如需在版本更新中展示，只需把 `"exam_countdown"` 加入 `releases.json` 对应版本的 `features` 数组即可。

---

## 8. 启动测试预览

1. 打开应用：设置 → 高级 → 功能模块 → `flag-oobe-test`。
2. 打开“启用 OOBE 测试”（该开关持久化在本地 `app_prefs.json`）。
3. 点击“立即预览”（瞬时触发器，打开选择器后自动复位为关闭）。
4. 在弹窗中选择“首次使用”、“新版本介绍”或“全部功能”。

---

## 9. 添加新的预览组件

1. 在 `OobePreviewType`（`oobe_models.dart`）及 `parsePreviewType` 中注册新类型枚举。
2. 在 `OobePreviewStage`（`oobe_previews.dart`）中添加对应纯展示组件，遵守 `oobeMotionEnabled` 与静默暂停规则，并使用虚构数据。
3. 在 JSON 配置的 `preview.type` 中引用该类型名称。

---

## 10. 测试状态与正式状态隔离方式

- 测试入口仅由 `OobeTestController` 控制，默认 `false`，不接入 `main.dart` 启动链路。
- 预览过程全部运行在全屏临时路由 `OobeScreen` 内，所有开关、模拟登录、模拟隐私勾选与主题预览仅写入内存对象 `OobeTestSessionState` 与 `OobePreviewThemeState`。
- 退出预览或关闭 `flag-oobe-test` 时立即销毁会话并恢复应用真实主题与页面，绝不读写 `SettingsStorage`、`ThemeController`、`WelcomeFlow` 状态或 `OobeStateStorage`。

---

## 11. 未来正式上线入口与当前未开放能力

- **未来正式上线需要接入的入口**：在应用启动完成主框架初始化且无高优先级深链待处理时，由正式发布开关控制调用 `OobeFlowResolver.decideFormal(...)`，根据决策结果弹出正式引导并在完成后写入 `OobeStateStorage.saveFormal(...)`。
- **当前尚未开放的能力**：
  - 自动在首次安装或应用升级时弹出新 OOBE（当前仍保留原有 `WelcomeFlow`）。
  - 真实业务写入适配器（真实登录、真实系统权限申请、真实桌面组件添加、真实通知调度）。
  - 远程 OOBE 配置下发与灰度覆盖（当前仅实现 `OobeConfigSource` 抽象接口与本地资源实现）。
