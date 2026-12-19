/// 功能组开关（Feature Gates，Flag-1xxx）注册表与持久化层。
///
/// 与 `flags`（开发者选项里的 1.x / 2.x 调谐开关）的区别：
///
///   - `flags` 的键是开发者面板上的**按钮**，语义面向调试与预留；
///   - 本模块的键是**产品功能组**，每一个都对应一段真实业务代码，
///     关闭即静默下线该功能（不弹窗、不报错、不留空位）。
///
/// 编号规则（Flag-1001 起，按功能域分段，段内留空位供后续增补）：
///
///   1001–1009  仪表板
///   1010–1019  成绩单
///   1020–1029  方案计算
///   1030–1039  通知转发
///   1040–1049  引导页
///   1050–1059  应用外壳与系统集成
///   1060–1069  更新与远程控制
///   1070–1079  数据与缓存
///   1080–1089  登录与会话
///   1090–1095  后端监控
///   1096–1099  方案计算（修读进度的第二批细分能力，1020–1029 段已满）
///   1102–      扩展业务能力（1100/1101 已由本机修读进度开关占用）
///
/// 设计约定：
///
///   - **默认全部开启**（除 [defaultGatesOff] 显式列出的 Beta 能力）。
///   - 关闭 = 静默隐藏/跳过。不抛异常、不写错误日志、不提示"功能已禁用"。
///   - 读：磁盘缺键时用默认值补齐，**仅在真的补了键时回写**。
///   - 文件损坏 / 顶层非 Map / 值非 bool：回退默认值，绝不让坏文件把产品打挂。
///   - 写：整体覆盖 + 原子写（复用 [CacheStorage.atomicWriteJson]）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:grademonitor/core/logger/app_logger.dart';

import 'cache_storage.dart';
import 'remote_gates_storage.dart';

/// 功能组开关（Feature Gates，Flag-1xxx）存储与查询层。
class FeatureGatesStorage {
  FeatureGatesStorage._();

  static final AppLogger _logger = AppLogger('feature_gates_storage');

  /// 本地功能组开关文件路径（`feature_gates.json`）。
  static String get gatesFile =>
      CacheStorage.getDataFilePath('feature_gates.json');

  // ---------------------------------------------------------------------------
  // 注册表：id -> {name, desc, group}
  //
  // 这里是**唯一事实来源**：前端通过 /api/features 拿到同一份表，
  // 桌面功能对照表也由它生成。改名/改编号必须三处同步（本文件、契约文档、桌面表）。
  // ---------------------------------------------------------------------------
  static const Map<String, Map<String, String>> _gateRegistry = {
    // ---------- 1001–1009 仪表板 ----------
    'Flag-1001': {
      'name': '监控状态与启停',
      'desc': '仪表板顶部的监控运行状态指示、启动/停止监控按钮，以及监控是否自动拉起。',
      'group': '仪表板',
    },
    'Flag-1002': {
      'name': '立即查询',
      'desc': '仪表板“立即查询”按钮，无视定时器立刻向教务请求一次成绩与排名。',
      'group': '仪表板',
    },
    'Flag-1003': {
      'name': '最新出分卡片',
      'desc': '展示最近一次成绩或排名变动的结构化卡片（课程名、绩点、位次变化）。',
      'group': '仪表板',
    },
    'Flag-1004': {
      'name': '统计卡片组',
      'desc': '底部五张统计卡：GPA、班级排名、专业排名、修读课程、查询次数。',
      'group': '仪表板',
    },
    'Flag-1005': {
      'name': '仪表板选课指南入口',
      'desc': '仪表板标题旁展示的“选课指南”快捷入口，可在选课开启期间远程启用、结束后关停。',
      'group': '仪表板',
    },
    // ---------- 1010–1019 成绩单 ----------
    'Flag-1010': {
      'name': '课程搜索',
      'desc': '成绩单页按课程名称实时过滤的搜索框。',
      'group': '成绩单',
    },
    'Flag-1011': {
      'name': '学期筛选',
      'desc': '按学期下拉筛选成绩，含“全部”选项。',
      'group': '成绩单',
    },
    'Flag-1012': {
      'name': '核心绩范围筛选',
      'desc': '“全部课程 / 核心绩课程”范围切换，复用核心绩白名单集合。',
      'group': '成绩单',
    },
    'Flag-1013': {
      'name': '核心绩徽标',
      'desc': '工具栏右侧的核心绩数值、课程计数与口径说明悬浮提示。',
      'group': '成绩单',
    },
    'Flag-1014': {
      'name': '学期统计卡',
      'desc': '按学期汇总的课程门数、学分与 GPA 卡片行。',
      'group': '成绩单',
    },
    'Flag-1015': {
      'name': '表格排序',
      'desc': '点击表头对八列（学期/课程名/学分/平时/期末/加权/绩点/平均绩点）排序。',
      'group': '成绩单',
    },
    'Flag-1016': {
      'name': '隐藏未知课程',
      'desc': '过滤课程名为“未知课程”的记录，列表与统计同步生效。',
      'group': '成绩单',
    },
    // ---------- 1020–1029 方案计算 ----------
    'Flag-1020': {
      'name': '方案切换',
      'desc': '811 政策 / 82 政策单选切换及其算式说明。',
      'group': '方案计算',
    },
    'Flag-1021': {
      'name': '核心绩输入卡',
      'desc': '核心绩自动计算值与双击进入的自定义编辑态，含“恢复自动”按钮。',
      'group': '方案计算',
    },
    'Flag-1022': {
      'name': '学术与综合输入',
      'desc': '学术成绩（0–4.0）与综合素质拓展（0–4.0）手工输入项。',
      'group': '方案计算',
    },
    'Flag-1023': {
      'name': '计算结果卡',
      'desc': '按所选方案算出并展示学业综合成绩结果。',
      'group': '方案计算',
    },
    'Flag-1024': {
      'name': '培养方案入口',
      'desc': '按年级打开加密培养方案 PDF 的入口；受开发者开关 1.1 影响是否放开全部年级。',
      'group': '方案计算',
    },
    'Flag-1025': {
      'name': '修读进度',
      'desc': '按年级与专业比对培养方案，展示模块与子项学分进度，含课程类别本地调整与免修记录。',
      'group': '方案计算',
    },
    'Flag-1026': {
      'name': '修读进度高级分类（Beta）',
      'desc':
          '把“通识课程群”等粗粒度子项按成绩单原始类别再细拆一层（新生研讨课、心理健康教育、美育课程…）。'
          '细化依赖成绩单类别名的完整程度，不同年级覆盖不一，故出厂关闭，仅供遥测与尝鲜。',
      'group': '方案计算',
    },
    'Flag-1027': {
      'name': '修读进度：体测计算器',
      'desc': '按 (大一+大二+大三)×50% + 大四×50% 计算毕业体测成绩，支持填毕业成绩反推各学年最低要求。',
      'group': '方案计算',
    },
    'Flag-1028': {
      'name': '修读进度：自定义匹配规则',
      'desc': '允许用户用“课程名或类别名 = 培养方案子项”的形式手工建立归类规则，规则本地持久化。',
      'group': '方案计算',
    },
    'Flag-1029': {
      'name': '修读进度：不及格课程过滤',
      'desc': '总成绩 ≤59 分或等级为 F 的课程不计入学分；同名课程重修通过后旧的不及格记录被覆盖。',
      'group': '方案计算',
    },
    // ---------- 1030–1039 通知转发 ----------
    'Flag-1030': {
      'name': 'Bark 通道',
      'desc': '通过 Bark 推送到 iOS 设备，含地址配置与启用开关。',
      'group': '通知转发',
    },
    'Flag-1031': {
      'name': 'MeoW 通道',
      'desc': '通过 MeoW 推送到 iOS 设备，含昵称配置与启用开关。',
      'group': '通知转发',
    },
    'Flag-1032': {
      'name': 'ntfy 通道',
      'desc': '通过 ntfy 服务端与主题推送到任意订阅端，含服务器地址配置。',
      'group': '通知转发',
    },
    'Flag-1033': {
      'name': '通道测试',
      'desc': '各转发通道的“测试通道”按钮，立即发送一条测试推送。',
      'group': '通知转发',
    },
    // ---------- 1040–1049 引导页 ----------
    'Flag-1040': {
      'name': '法律声明页',
      'desc': '首次启动的免责声明与协议正文，含 10 秒倒计时与同意勾选。',
      'group': '引导页',
    },
    'Flag-1041': {
      'name': '登录方式选择',
      'desc': '引导页的登录方式选项卡（教务直连 / CAS / 统一身份认证）。',
      'group': '引导页',
    },
    'Flag-1042': {
      'name': '账号登录',
      'desc': '学号密码输入、验证码获取与提交登录的完整表单。',
      'group': '引导页',
    },
    'Flag-1043': {
      'name': '监控设置引导',
      'desc': '引导页的监控时间段、轮询间隔与监控项目配置。',
      'group': '引导页',
    },
    'Flag-1044': {
      'name': '通知模式引导',
      'desc': '引导页的详细 / 简洁通知模式选择。',
      'group': '引导页',
    },
    'Flag-1045': {
      'name': '完成页',
      'desc': '引导流程收尾的配置摘要与进入主界面。',
      'group': '引导页',
    },
    // ---------- 1050–1059 应用外壳与系统集成 ----------
    'Flag-1050': {
      'name': '自绘标题栏',
      'desc': '顶部自绘标题栏：应用名、拖拽区、最小化/最大化/关闭按钮。',
      'group': '应用外壳',
    },
    'Flag-1051': {
      'name': '侧边导航',
      'desc': '左侧导航栏及五个页面切换入口。',
      'group': '应用外壳',
    },
    'Flag-1052': {
      'name': '系统托盘',
      'desc': '菜单栏 / 任务栏托盘图标与右键菜单（开启主界面、退出程序）。',
      'group': '应用外壳',
    },
    'Flag-1053': {
      'name': '原生系统通知',
      'desc': '成绩与排名变动时弹出的系统通知，含 osascript 兜底路径。',
      'group': '应用外壳',
    },
    'Flag-1054': {
      'name': '通知点击唤起',
      'desc': '点击系统通知时把主窗口提到前台。',
      'group': '应用外壳',
    },
    'Flag-1055': {
      'name': '开机自启动',
      'desc': '随系统登录自动启动应用，受设置页开关控制。',
      'group': '应用外壳',
    },
    'Flag-1056': {
      'name': '修读进度 Beta 标签',
      'desc': '侧边栏与修读进度页标题旁的 Beta 标签，可由云控静默移除。',
      'group': '应用外壳',
    },
    // ---------- 1060–1069 更新与远程控制 ----------
    'Flag-1060': {
      'name': '检查更新',
      'desc': '向 GitHub Releases 查询新版本并与本地版本比对。',
      'group': '更新与远程',
    },
    'Flag-1061': {
      'name': '应用内下载',
      'desc': '在应用内下载安装包到“下载”文件夹，含进度与原子改名。',
      'group': '更新与远程',
    },
    'Flag-1062': {
      'name': '自动安装替换',
      'desc': '下载完成后退出应用并自动替换安装的完整流程。',
      'group': '更新与远程',
    },
    'Flag-1063': {
      'name': '安装包签名校验',
      'desc': 'Ed25519 + SHA-256 校验清单，无有效签名则拒绝自动安装。',
      'group': '更新与远程',
    },
    'Flag-1064': {
      'name': '114 号段广播',
      'desc': '右上角广播通知卡（仅“好”一个按钮），由 Releases 号段控制。',
      'group': '更新与远程',
    },
    'Flag-1065': {
      'name': '蓝屏开发者提醒',
      'desc': 'developer-alert 通道下发的蓝色整页提醒，点“好”即关闭。',
      'group': '更新与远程',
    },
    'Flag-1066': {
      'name': '红屏停用页',
      'desc': 'service-suspension 通道下发的红色整页停用，可远程终止客户端使用。',
      'group': '更新与远程',
    },
    'Flag-1067': {
      'name': '查询滥用保护',
      'desc': '60 秒滑窗内查询超阈值的客户端自动禁用，防止对教务高频请求。',
      'group': '更新与远程',
    },
    'Flag-1068': {
      'name': 'GitHub 远程内容获取',
      'desc': '通过 GitHub 获取除检查更新外的远程功能开关与通知内容，关闭后仅保留检查更新请求。',
      'group': '更新与远程',
    },
    // ---------- 1070–1079 数据与缓存 ----------
    'Flag-1070': {
      'name': '成绩本地缓存',
      'desc': '把成绩落到 local_grades.json，用于增量比对与离线展示。',
      'group': '数据与缓存',
    },
    'Flag-1071': {
      'name': '排名本地缓存',
      'desc': '把专业排名与班级排名落到 local_ranks.json。',
      'group': '数据与缓存',
    },
    'Flag-1072': {
      'name': '最近变动记录',
      'desc': '把最近一次成绩/排名变动写入 recent_change.json 供仪表板读取。',
      'group': '数据与缓存',
    },
    'Flag-1073': {
      'name': '查询次数统计',
      'desc': '累计查询次数并落盘，用于统计卡展示与首次查询判定。',
      'group': '数据与缓存',
    },
    'Flag-1074': {
      'name': 'WebSocket 实时推送',
      'desc': '后端事件经 /ws/events 推到前端，触发界面自动刷新与通知。',
      'group': '数据与缓存',
    },
    'Flag-1075': {
      'name': '培养方案查看器',
      'desc': '解密 assets/curricula 下的加密 PDF 并在本机浏览器打开。',
      'group': '数据与缓存',
    },
    // ---------- 1080–1089 登录与会话 ----------
    'Flag-1080': {
      'name': '教务直连登录',
      'desc': 'jw 模式：直接 POST 教务系统拿会话，通常无需验证码。',
      'group': '登录与会话',
    },
    'Flag-1081': {
      'name': 'CAS 统一认证',
      'desc': 'cas 模式：走统一身份认证，强制验证码，CASTGC 可静默续期。',
      'group': '登录与会话',
    },
    'Flag-1082': {
      'name': '传统登录',
      'desc': '传统登录模式通过旧版授权流程获取教务会话。',
      'group': '登录与会话',
    },
    'Flag-1083': {
      'name': '会话恢复',
      'desc': '启动时尝试复用已保存的会话，避免每次重新登录。',
      'group': '登录与会话',
    },
    'Flag-1084': {
      'name': '退出登录',
      'desc': '清除凭据、停止监控并清空会话，保留成绩缓存。',
      'group': '登录与会话',
    },
    'Flag-1085': {
      'name': '验证码获取',
      'desc': '向教务请求验证码图片并支持点击刷新。',
      'group': '登录与会话',
    },
    // ---------- 1090–1099 后端监控 ----------
    'Flag-1090': {
      'name': '成绩自动监控',
      'desc': '后端循环按间隔查询成绩并比对增量。',
      'group': '后端监控',
    },
    'Flag-1091': {
      'name': '排名自动监控',
      'desc': '后端循环查询专业排名与班级排名变动，与成绩监控独立开关。',
      'group': '后端监控',
    },
    'Flag-1092': {
      'name': '监控时间窗',
      'desc': '仅在设定的起止时间内查询，窗外休眠。',
      'group': '后端监控',
    },
    'Flag-1093': {
      'name': '安全模式随机间隔',
      'desc': '在实际间隔 ±100 秒内随机取值，降低账号被风控的风险。',
      'group': '后端监控',
    },
    'Flag-1094': {
      'name': '首轮查询不等待',
      'desc': '首次查询完成后立即继续，不空等一个完整间隔。',
      'group': '后端监控',
    },
    'Flag-1095': {
      'name': '启动通知',
      'desc': '应用启动时发送一条就绪提示通知。',
      'group': '后端监控',
    },
    'Flag-1096': {
      'name': '修读进度：子项课程明细',
      'desc': '子项可展开查看已计入的课程、成绩与学分，并按必修/选修/不计成绩分组。',
      'group': '方案计算',
    },
    'Flag-1097': {
      'name': '修读进度：未归类课程手工归类',
      'desc': '未自动匹配的课程逐门提供培养方案子项下拉，用户指定的类别本地持久化。',
      'group': '方案计算',
    },
    'Flag-1098': {
      'name': '修读进度：免修与课程替代备注',
      'desc': '记录学院认定的免修、替代与课程替换情况，仅本地保存，供人工核对。',
      'group': '方案计算',
    },
    'Flag-1099': {
      'name': '修读进度：进度条虚线渲染',
      'desc': '进度条未完成段以浅色虚线补齐，替代留空，便于看出还差多少。',
      'group': '方案计算',
    },
    'Flag-1102': {
      'name': '修读进度：选课指南入口',
      'desc': '修读进度页顶部与培养方案并排展示的“选课指南”快捷入口，打开外部选课信息共享与社区链接。',
      'group': '方案计算',
    },
    // ---------- 1103–1112 扩展业务（课表 / 讲座 / 签到 / 规划） ----------
    'Flag-1103': {
      'name': '课表与日程',
      'desc': '仪表板课表视图、离线学期缓存、自定义日程、上课提醒与 ICS 导出；关闭后回退经典统计卡。',
      'group': '课表',
    },
    'Flag-1104': {
      'name': '课表自动监控',
      'desc': '后台按周期读取课表与调停课并比对增改；默认关闭，开启后独立调度。',
      'group': '课表',
    },
    'Flag-1105': {
      'name': '讲座报名',
      'desc': '讲座发现、详情、我的活动与官方入口；关闭后隐藏入口与页面。',
      'group': '讲座',
    },
    'Flag-1107': {
      'name': '讲座订阅提醒',
      'desc': '后台按周期匹配新发布、开放报名、满员释放、即将截止、改期与积分到账；首轮只建基线。',
      'group': '讲座',
    },
    'Flag-1108': {
      'name': '活动积分',
      'desc': '讲座页“活动积分”标签：累计、本学期、分类、明细、待发放与个人目标（本地）。',
      'group': '讲座',
    },
    'Flag-1109': {
      'name': '签到码识别',
      'desc': '本机离线解码图片、剪贴板、拖放或相机中的二维码并校验官方来源。',
      'group': '签到',
    },
    'Flag-1110': {
      'name': '原生签到提交',
      'desc': '应用内直接向学校提交签到。原生流程与动态码要求尚未核实，默认关闭，仅跳转官方流程。',
      'group': '签到',
    },
    'Flag-1111': {
      'name': '日程冲突检测',
      'desc': '课程、已报名讲座与自定义日程之间的时间冲突提示与通勤时间预留。',
      'group': '课表',
    },
    'Flag-1112': {
      'name': '预计进度与模拟成绩',
      'desc': '学业规划中把在修课程计入预计进度（不计已获学分）、手工关联与独立模拟成绩。',
      'group': '学业发展',
    },
    'Flag-1113': {
      'name': '实时相机扫码与手电筒',
      'desc': '移动端扫码签到直接请求相机权限并开启实时预览与手电筒控制；关闭后仅保留图片识别。',
      'group': '签到',
    },
    'Flag-1114': {
      'name': '学务中心形势与政策积分',
      'desc': '活动积分页复用修读进度形势与政策积分接口，展示讲座分与研讨分并共享 CAS 静默会话。',
      'group': '学务中心',
    },
    'Flag-1115': {
      'name': '自定义日程周次选择',
      'desc': '添加/编辑自定义日程时支持 1–16 周自选、单周、双周、全选并按周次展开。',
      'group': '课表',
    },
    'Flag-1116': {
      'name': '寒暑假学期过滤',
      'desc': '课表选择学期默认隐藏含“寒假/暑假”字样的空学期，可在设置-高级中切换显示。',
      'group': '课表',
    },
    'Flag-1117': {
      'name': '日视图极简时间卡片',
      'desc': '移动端日视图课程卡片隐藏节次标签，仅居中展示开始与结束时间及箭头。',
      'group': '课表',
    },
    'Flag-1118': {
      'name': '监控与提醒开发中提示',
      'desc': '点击课表变动监控、讲座订阅提醒、余位/未开放提醒及对应动态通知时提示开发中。',
      'group': '全局',
    },
  };

  /// 出厂默认关闭的例外：Beta 能力的覆盖面取决于上游数据质量，开出来会让用户
  /// 看到半成品，因此默认关，只由遥测/开发者面板显式打开。
  static const Set<String> defaultGatesOff = {
    'Flag-1026',
    'Flag-1104',
    'Flag-1110',
  };

  // 正式开放前，仅显式指定编译参数的测试包允许用户自行启用。
  static const timetableMonitorAvailable =
      bool.fromEnvironment('ENABLE_TIMETABLE_MONITOR');

  static const serverModules = {
    'Flag-1103', 'Flag-1104', 'Flag-1105', 'Flag-1107',
    'Flag-1108', 'Flag-1109', 'Flag-1111', 'Flag-1112',
  };

  /// 功能组开关完整注册表（唯一事实来源）。
  static Map<String, Map<String, String>> get gateRegistry => _gateRegistry;

  /// 默认开关表：除 [defaultGatesOff] 外全部默认开启。
  static Map<String, bool> get defaultGates => <String, bool>{
    for (final gid in _gateRegistry.keys) gid: !defaultGatesOff.contains(gid),
  };

  /// 读取原始 JSON；任何异常都返回空 Map（交由 [loadGates] 补默认值）。
  static Map<String, dynamic> _readRaw() {
    final file = File(gatesFile);
    if (!file.existsSync()) {
      return <String, dynamic>{};
    }
    try {
      final rawText = file.readAsStringSync(encoding: utf8);
      final data = jsonDecode(rawText);
      if (data is! Map) {
        _logger.error('feature_gates.json 顶层结构异常，回退默认开关');
        return <String, dynamic>{};
      }
      return Map<String, dynamic>.from(data);
    } catch (e) {
      _logger.error('读取 feature_gates.json 失败，回退默认开关: $e');
      return <String, dynamic>{};
    }
  }

  /// 返回完整功能组开关表（注册表全键 + 磁盘值）。
  ///
  /// 只有磁盘上缺键（或值不是 bool）时才补默认并回写；内容完整时不写盘。
  static Map<String, bool> loadGates() {
    final raw = _readRaw();
    final defaults = defaultGates;
    final gates = Map<String, bool>.from(defaults);
    var changed = false;

    for (final gid in defaults.keys) {
      final value = raw[gid];
      if (raw.containsKey(gid) && value is bool) {
        gates[gid] = value;
      } else {
        changed = true;
      }
    }

    // 磁盘上可能残留已下线的旧编号：忽略即可，不主动删除（保留回滚余地）
    if (changed) {
      try {
        CacheStorage.atomicWriteJson(gatesFile, gates);
        _logger.info('feature_gates.json 已补齐缺失开关并回写');
      } catch (e) {
        _logger.warning('回写 feature_gates.json 失败: $e');
      }
    }

    return gates;
  }

  /// 整体覆盖写入；只保留注册表内的键，缺失键补默认值。
  static Map<String, bool> saveGates(Map<String, bool> gates) {
    final payload = Map<String, bool>.from(defaultGates);
    for (final entry in gates.entries) {
      if (payload.containsKey(entry.key)) {
        payload[entry.key] = entry.value;
      }
    }
    CacheStorage.atomicWriteJson(gatesFile, payload);
    _logger.info('feature_gates.json 已写入（${payload.length} 个功能组开关）');
    return payload;
  }

  /// 设置单个功能组开关并返回写入后的完整表；未知编号直接忽略。
  static Map<String, bool> setGate(String gid, bool value) {
    var gates = loadGates();
    if (defaultGates.containsKey(gid)) {
      gates[gid] = value;
      gates = saveGates(gates);
    }
    return gates;
  }

  /// 远程下发的覆盖值（`feature_gates_remote.json`）。
  ///
  /// 任何异常都按"无远程覆盖"处理——远程层不该拖垮本地功能。
  static Map<String, bool> _remoteOverrides() {
    try {
      final remote = RemoteGatesStorage.loadRemote();
      final gates = remote['gates'];
      if (gates is Map<String, bool>) {
        return gates;
      }
      if (gates is Map) {
        final result = <String, bool>{};
        gates.forEach((key, value) {
          if (key is String && value is bool) {
            result[key] = value;
          }
        });
        return result;
      }
      return const <String, bool>{};
    } catch (_) {
      return const <String, bool>{};
    }
  }

  /// 本地值叠加远程覆盖后的最终开关表。
  ///
  /// `remote ?? local ?? True`：远程只管它显式列出的键。
  /// 若显式传入 [remoteOverrides]，则直接叠加该覆盖表；否则读取磁盘远程覆盖。
  static Map<String, bool> effectiveGates({
    Map<String, bool>? remoteOverrides,
  }) {
    final merged = loadGates();
    final optedIn = merged['Flag-1104'] == true;
    for (final id in serverModules) {
      merged[id] = !defaultGatesOff.contains(id);
    }
    final overrides = remoteOverrides ?? _remoteOverrides();
    for (final entry in overrides.entries) {
      if (merged.containsKey(entry.key)) {
        merged[entry.key] = entry.value;
      }
    }
    merged['Flag-1104'] = timetableMonitorAvailable &&
        optedIn && overrides['Flag-1104'] != false;
    return merged;
  }

  /// 读取单个功能组开关（本地值叠加远程覆盖）。
  ///
  /// 未知编号视为**开启**：业务代码里写错一个编号不应该把功能静默吞掉，
  /// 宁可失效也不要造成"功能凭空消失"。
  ///
  /// 优先级：远程覆盖 > 本地 feature_gates.json > 默认 true。
  static bool gateEnabled(String gid) {
    final overrides = _remoteOverrides();
    if (gid == 'Flag-1104') {
      return timetableMonitorAvailable &&
          overrides[gid] != false && loadGates()[gid] == true;
    }
    if (overrides.containsKey(gid)) {
      return overrides[gid]!;
    }
    if (serverModules.contains(gid)) return !defaultGatesOff.contains(gid);
    return loadGates()[gid] ?? true;
  }

  /// 注册表 + 当前生效状态列表，对应 Python 侧 `registry_payload()`。
  static List<Map<String, dynamic>> registryPayload() {
    final gates = effectiveGates();
    return <Map<String, dynamic>>[
      for (final entry in _gateRegistry.entries)
        <String, dynamic>{
          'id': entry.key,
          'name': entry.value['name'] ?? '',
          'desc': entry.value['desc'] ?? '',
          'group': entry.value['group'] ?? '',
          'enabled': gates[entry.key] ?? true,
        },
    ];
  }

  /// 完整描述当前功能组开关，完全对齐 Python 侧 `GET /api/features` 返回结构：
  /// `{"features": [{"id": ..., "name": ..., "desc": ..., "group": ..., "enabled": ...}, ...]}`。
  static Map<String, dynamic> describeGates() {
    return <String, dynamic>{'features': registryPayload()};
  }
}
