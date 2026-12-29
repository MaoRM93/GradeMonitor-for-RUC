/// 校园服务门户目录页（「全部」「学习」「预约」「办事」+ 右侧 ★-A-Z-# 索引）。
///
/// 关键原则：
/// - 全部 298 条入口均绑定通过 Chrome DevTools 获取并打包的真实学校原始图标，严禁自绘。
/// - 默认静默同步最新权限；不展示无权限、范围外或重复合并项，不显示内部追踪号。
/// - 顶部采用与学务中心一致的连续折叠导航栏 + 固定分段胶囊（SectionSwitch），
///   搜索入口收敛至右上角搜索图标；列表支持右侧 ★-A-Z-# 索引快速定位。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:grademonitor/backend/auth/cas_login.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/service/portal/portal_catalog_service.dart';
import 'package:grademonitor/backend/service/portal/portal_models.dart';
import 'package:grademonitor/backend/service/portal/portal_webview_service.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/providers/settings_provider.dart';
import 'package:grademonitor/views/portal/portal_favorites_grid.dart';
import 'package:grademonitor/views/portal/portal_icon_view.dart';
import 'package:grademonitor/views/portal/portal_webview_page.dart';
import 'package:grademonitor/widgets/collapsing_top_bar.dart';
import 'package:grademonitor/widgets/section_switch.dart';

const List<String> _kIndexLetters = <String>[
  '★',
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
  '#',
];

/// 按 PKT110 实机排查结果整理的异常校园服务（空白页 82 + 网关错误 6 + 无权限 5 + 不支持 Android 1）。
/// 受「设置 → 高级 → 隐藏异常校园服务」开关控制。
const Set<String> _kUnavailableServiceNames = <String>{
  // 无权限（5）
  '本科教学制度规范化管理平台',
  '商学院2026级专业学位研究生外语课程免修免考申请（MBA专业硕士）',
  '宿舍管理',
  '学生信息管理',
  '研究生教育信息系统',
  // Bad Gateway 网关错误（6）
  '毕业生各类学籍档案查阅补办',
  '毕业生学历学位核实',
  '档案馆-需求采集办理系统（预约前台）',
  '开具四六级成绩证明',
  '提供毕业证书、学位证书补办所需材料',
  '学术世界',
  // 不支持 Android 访问（1）
  '人大商学院OA系统',
  // 空白页（82）
  '毕业生宿舍自购电退电费',
  '毕业生就业政审查阅档案',
  '毕业生户口迁出',
  '版权维权',
  '产后访视',
  '出国用中英文学籍档案证明自助打印',
  '出生（亲属关系）佐证证明办理',
  '存档证明办理',
  '藏书馆图书借阅',
  '党员集中培训',
  '大创、本科生科研基金项目信息变更申请',
  '大创、本科生科研基金项目立项/结项证明申请',
  '打印复印扫描服务',
  '档案内容复印',
  '档案转递办理及状态查询',
  '个人所得税综合所得年度汇算清缴',
  '公费医疗报销',
  '古籍图书预约',
  '古籍部图书复制',
  '馆际互借服务',
  '会计档案查阅（纸质件或2019年后凭证附件）',
  '婚育、生育证明',
  '横向项目与纵向二类项目合同类文件审核、签章',
  '横向项目与纵向二类项目结项',
  '横纵向课题入账',
  '还借款（报销还借款、线上还借款、线下还借款）',
  '借款',
  '境外汇款',
  '开具《居住登记卡介绍信》《居住证介绍信》',
  '开具学籍状态变动证明',
  '开具集体户籍有关证明信',
  '开具非北京户籍大学生出入境证件办理所需相关材料',
  '开通明德楼进门闸机权限',
  '科技查新',
  '科技类横向科研项目合同签订',
  '科技类横向科研项目投标及申报',
  '科技类横向科研项目结余经费再立项',
  '科技类科研项目相关材料加盖学校公章',
  '科技类纵向科研项目经费校外拨转',
  '科技类纵向科研项目结余经费再立项',
  '科技类纵向科研项目预算调整',
  '科研经费校外拨转',
  '科研项目结项',
  '课程认定申请',
  '立德楼、明德楼教室区域遗留物品领取事项',
  '立德楼储物柜相关使用事项咨询',
  '领取叶酸',
  '其他收入确认',
  '清华东路校区物业综合办理（办公室开门，设备、设施报修，录像查询，外来人员进入、物品进出，临时消杀，健康驿站人员监测）',
  '人大文化科技园入园指南',
  '数据库咨询',
  '申请军训或体质测试免、减、缓医疗证明',
  '申请资信证明',
  '图书外借与归还',
  '图书赔偿金、违约金缴纳',
  '文化大厦和兴发大厦会议室场地租赁',
  '文献传递服务',
  '文科类科研项目外协合作协议签订及经费外拨',
  '文科类科研项目结余经费申请新立项目',
  '文科类科研项目预算调整',
  '文科类纵向科研项目子课题校内立项',
  '网上预算申报系统',
  '休学期间或赴境外交换期间课程成绩注销申请',
  '学生公寓服务热线',
  '学生公寓门锁维修与钥匙配制',
  '学生劳务费及奖助学金发放',
  '学生国家公派项目、校级出国交流项目派出业务',
  '心理门诊预约挂号',
  '校园卡补办业务',
  '校园纪念品采购',
  '校车使用预订申请',
  '线上参加国际学术会议备案',
  '因公出国用汇',
  '因公出国（境）外汇业务',
  '孕产妇建立母子健康档案',
  '用户培训',
  '疫苗接种及咨询、开具疫苗接种证明',
  '专题/定题检索',
  '中关村校区国内学生公寓入住申请',
  '中国人民大学大学生创业园入驻流程',
  '在学本科生成绩查询表盖章',
  '在校生学宿费缴纳',
};

class PortalPage extends ConsumerStatefulWidget {
  const PortalPage({super.key, this.embedded = false});

  /// 作为底部导航主标签挂载时为 true（隐藏返回箭头）。
  final bool embedded;

  @override
  ConsumerState<PortalPage> createState() => _PortalPageState();
}

class _PortalPageState extends ConsumerState<PortalPage> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _sectionKeys = <String, GlobalKey>{};

  PortalCatalogSnapshot? _snapshot;
  Set<String> _favorites = <String>{};
  String _selectedGroup = '全部'; // '全部' | '学习' | '预约' | '办事'
  bool _loading = true;
  bool _refreshing = false;
  String _query = '';
  String? _activeIndexLetter;
  int _favoritesRevision = 0;
  int _loadGeneration = 0;
  int _syncGeneration = 0;
  String? _refreshingAccount;

  @override
  void initState() {
    super.initState();
    appPrefsRevisionProvider.addListener(_onPrefsChanged);
    Future.microtask(_loadAndSync);
  }

  void _onPrefsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _loadGeneration++;
    _syncGeneration++;
    appPrefsRevisionProvider.removeListener(_onPrefsChanged);
    _scrollController.dispose();
    super.dispose();
  }

  String _currentAccount() => ref.read(settingsProvider).username.trim();

  void _onAccountChanged(String nextAccount) {
    _syncGeneration++;
    _refreshingAccount = null;
    if (mounted) {
      setState(() {
        _snapshot = null;
        _favorites = const <String>{};
        _loading = true;
        _refreshing = false;
        _favoritesRevision++;
      });
    } else {
      _snapshot = null;
      _favorites = const <String>{};
      _loading = true;
      _refreshing = false;
    }
    Future.microtask(_loadAndSync);
  }

  Future<void> _loadAndSync() async {
    final generation = ++_loadGeneration;
    final account = _currentAccount();
    final sessionGen = PortalWebViewService.instance.generation;
    try {
      final snap = await PortalCatalogService.instance.loadSnapshot(
        account: account,
      );
      final favs = PortalCatalogService.instance.loadFavorites(account);
      if (!mounted ||
          generation != _loadGeneration ||
          account != _currentAccount() ||
          sessionGen != PortalWebViewService.instance.generation) {
        return;
      }
      setState(() {
        _snapshot = snap;
        _favorites = favs;
        _loading = false;
      });
      if (snap.isStale(maxAge: const Duration(hours: 24))) {
        unawaited(_syncPermissionsSilently(account));
      }
    } catch (_) {
      if (!mounted ||
          generation != _loadGeneration ||
          account != _currentAccount() ||
          sessionGen != PortalWebViewService.instance.generation) {
        return;
      }
      setState(() {
        _loading = false;
      });
    }
  }

  Future<void> _syncPermissionsSilently(String account) async {
    if (_refreshing && _refreshingAccount == account) return;
    final syncGen = ++_syncGeneration;
    final sessionGen = PortalWebViewService.instance.generation;
    _refreshingAccount = account;
    if (mounted) {
      setState(() => _refreshing = true);
    } else {
      _refreshing = true;
    }
    final session = CasLogin.newSession();
    bool isStillValid() =>
        mounted &&
        syncGen == _syncGeneration &&
        _currentAccount() == account &&
        sessionGen == PortalWebViewService.instance.generation;
    try {
      SessionStore.loadSession(session);
      final updated = await PortalCatalogService.instance.refreshFromSession(
        account: account,
        session: session,
        shouldPersist: isStillValid,
      );
      if (!isStillValid()) {
        return;
      }
      final favs = PortalCatalogService.instance.loadFavorites(account);
      setState(() {
        _snapshot = updated;
        _favorites = favs;
        _favoritesRevision++;
      });
    } catch (_) {
      // 静默失败，保留本地已核验快照。
    } finally {
      session.close();
      if (syncGen == _syncGeneration && _refreshingAccount == account) {
        _refreshingAccount = null;
        if (mounted) {
          setState(() => _refreshing = false);
        } else {
          _refreshing = false;
        }
      }
    }
  }

  Future<void> _openSearch() async {
    var draft = _query;
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('搜索校园服务'),
        content: TextFormField(
          autofocus: true,
          initialValue: draft,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: '事项名称、部门或分类',
          ),
          onChanged: (value) => draft = value,
          onFieldSubmitted: (value) => Navigator.of(context).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(''),
            child: const Text('清空'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(draft.trim()),
            child: const Text('搜索'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    setState(() => _query = result);
  }

  void _toggleFavorite(PortalEntry entry) {
    final account = _currentAccount();
    final updated = PortalCatalogService.instance.toggleFavorite(
      account,
      entry.stableKey,
    );
    setState(() {
      _favorites = updated;
      _favoritesRevision++;
    });
  }

  List<PortalEntry> _filteredItems() {
    final all = _snapshot?.items ?? const <PortalEntry>[];
    final q = _query.trim().toLowerCase();
    final hideUnavailable = AppPrefsStorage.readBool(
      AppPrefsStorage.portalHideUnavailableServices,
      fallback: true,
    );
    return all.where((item) {
      if (item.defaultHidden ||
          item.isExplicitlyDenied ||
          item.isExcludedFromUndergrad ||
          item.isMergedDuplicate) {
        return false;
      }
      if (hideUnavailable &&
          _kUnavailableServiceNames.contains(item.name.trim())) {
        return false;
      }
      if (_selectedGroup != '全部' && item.group != _selectedGroup) {
        return false;
      }
      if (q.isEmpty) return true;
      return item.name.toLowerCase().contains(q) ||
          item.department.toLowerCase().contains(q) ||
          item.category.toLowerCase().contains(q);
    }).toList();
  }

  /// 构建有序分区：`★`（收藏）→ `A`..`Z` → `#`。
  List<(String, List<PortalEntry>)> _buildSections(List<PortalEntry> items) {
    final favItems = items
        .where((e) => _favorites.contains(e.stableKey))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));

    final byLetter = <String, List<PortalEntry>>{};
    for (final item in items) {
      final raw = item.sortInitial.toUpperCase();
      final key = (raw.length == 1 &&
              raw.codeUnitAt(0) >= 65 &&
              raw.codeUnitAt(0) <= 90)
          ? raw
          : '#';
      byLetter.putIfAbsent(key, () => <PortalEntry>[]).add(item);
    }

    final sections = <(String, List<PortalEntry>)>[];
    if (_selectedGroup == '全部' && favItems.isNotEmpty) {
      sections.add(('★', favItems));
    }
    for (final letter in _kIndexLetters) {
      if (letter == '★') continue;
      final list = byLetter[letter];
      if (list != null && list.isNotEmpty) {
        list.sort((a, b) => a.name.compareTo(b.name));
        sections.add((letter, list));
      }
    }
    return sections;
  }

  GlobalKey _keyForSection(String letter) =>
      _sectionKeys.putIfAbsent(letter, () => GlobalKey());

  void _jumpToLetter(String letter, Set<String> availableLetters) {
    if (_activeIndexLetter != letter) {
      setState(() => _activeIndexLetter = letter);
      HapticFeedback.selectionClick();
    }
    if (!availableLetters.contains(letter)) return;
    final ctx = _sectionKeys[letter]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        alignment: 0.0,
      );
      return;
    }
    // 尚未构建的分区先按比例滚动到大致位置，再补一次精确对齐。
    final ordered = _kIndexLetters.where(availableLetters.contains).toList();
    final idx = ordered.indexOf(letter);
    if (idx >= 0 && _scrollController.hasClients) {
      final max = _scrollController.position.maxScrollExtent;
      final target = ordered.length <= 1
          ? 0.0
          : (max * idx / (ordered.length - 1)).clamp(0.0, max);
      _scrollController.jumpTo(target);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final retryCtx = _sectionKeys[letter]?.currentContext;
        if (retryCtx != null && mounted) {
          Scrollable.ensureVisible(retryCtx, alignment: 0.0);
        }
      });
    }
  }

  Future<void> _openEntry(PortalEntry entry, {bool openGuide = false}) async {
    if (!openGuide && entry.isExplicitlyDenied) {
      return;
    }

    if (!openGuide && entry.isExplicitlyClosed) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('暂未开放'),
          content: const Text('该事项在当前周期内尚未开放，请留意学校通知。'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }

    final targetUrl = openGuide && entry.guideUrl.isNotEmpty
        ? entry.guideUrl
        : entry.primaryUrl;

    if (targetUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该事项暂无可用入口地址')),
      );
      return;
    }

    final decision = PortalUrlPolicy.evaluate(targetUrl);
    if (decision == PortalNavigationDecision.promptExternal) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('打开外部网站'),
          content: Text(
            '「${entry.name}」位于校外域名：\n${PortalUrlPolicy.displayHost(targetUrl)}\n\n'
            '部分校外系统需要独立账号登录，是否使用系统浏览器打开？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('外部打开'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        final uri = Uri.tryParse(targetUrl);
        if (uri != null) {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      }
      return;
    }

    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PortalWebViewPage(
          entry: entry,
          initialUrl: targetUrl,
          account: _currentAccount(),
          isGuide: openGuide || entry.isOffline,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String>(
      settingsProvider.select((s) => s.username.trim()),
      (previous, next) {
        if (previous != next) {
          _onAccountChanged(next);
        }
      },
    );

    final colorScheme = Theme.of(context).colorScheme;
    final bgColor = Theme.of(context).scaffoldBackgroundColor;
    final topInset = MediaQuery.paddingOf(context).top;
    final items = _filteredItems();
    final sections = _buildSections(items);
    final availableLetters = sections.map((s) => s.$1).toSet();
    final hasQuery = _query.trim().isNotEmpty;

    final headerTrailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '刷新权限与目录',
          icon: _refreshing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded),
          onPressed: _refreshing
              ? null
              : () => unawaited(_syncPermissionsSilently(_currentAccount())),
        ),
        IconButton(
          tooltip: '搜索校园服务',
          icon: const Icon(Icons.search_rounded),
          color: hasQuery ? colorScheme.primary : null,
          onPressed: () => unawaited(_openSearch()),
        ),
      ],
    );

    final sectionSwitch = SectionSwitch<String>(
      expand: true,
      scrollable: false,
      selected: _selectedGroup,
      onSelected: (value) => setState(() => _selectedGroup = value),
      sections: const [
        (value: '全部', label: '全部', icon: Icons.apps_rounded),
        (value: '学习', label: '学习', icon: Icons.school_outlined),
        (value: '预约', label: '预约', icon: Icons.event_available_outlined),
        (value: '办事', label: '办事', icon: Icons.assignment_outlined),
      ],
    );

    return Scaffold(
      backgroundColor: bgColor,
      body: NestedScrollView(
        headerSliverBuilder: (context, _) => [
          SliverPersistentHeader(
            pinned: true,
            delegate: CollapsingTopBarDelegate(
              title: '校园服务',
              topInset: topInset,
              horizontalPadding: 16.0,
              backgroundColor: bgColor,
              titleColor: colorScheme.onSurface,
              expandedHeight: 68,
              collapsedHeight: 48,
              expandedFontSize: 26,
              collapsedFontSize: 18,
              expandedBottomOffset: 8,
              leading: widget.embedded
                  ? null
                  : IconButton(
                      tooltip: '返回',
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
              trailing: headerTrailing,
              revisionKey: (
                _refreshing,
                hasQuery,
                _selectedGroup,
                widget.embedded,
              ),
            ),
          ),
          SliverPersistentHeader(
            pinned: true,
            delegate: PinnedSegmentBarDelegate(
              height: 60,
              backgroundColor: bgColor,
              revisionKey: _selectedGroup,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: sectionSwitch,
              ),
            ),
          ),
        ],
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  if (hasQuery)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InputChip(
                          avatar: Icon(
                            Icons.search_rounded,
                            size: 16,
                            color: colorScheme.onSecondaryContainer,
                          ),
                          label: Text('搜索：$_query'),
                          onDeleted: () => setState(() => _query = ''),
                          visualDensity: VisualDensity.compact,
                          side: BorderSide.none,
                          backgroundColor: colorScheme.secondaryContainer,
                          labelStyle: TextStyle(
                            fontSize: 13,
                            color: colorScheme.onSecondaryContainer,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: sections.isEmpty
                        ? Center(
                            child: Text(
                              '未找到匹配的校园服务事项',
                              style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : Stack(
                            children: [
                              ListView.builder(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  4,
                                  34,
                                  28,
                                ),
                                itemCount: sections.length + 1,
                                itemBuilder: (context, index) {
                                  if (index == sections.length) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        20,
                                        12,
                                        12,
                                      ),
                                      child: Text(
                                        '${items.length} 个项目\n如未看到您想要的事项，请检查当前账号权限，或到“设置-高级”内关闭“隐藏异常校园服务”开关尝试访问。',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 12,
                                          height: 1.5,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    );
                                  }
                                  final (letter, secItems) = sections[index];
                                  return Column(
                                    key: _keyForSection(letter),
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          8,
                                          14,
                                          8,
                                          6,
                                        ),
                                        child: Text(
                                          letter == '★' ? '★ 收藏' : letter,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                            color: colorScheme.primary,
                                          ),
                                        ),
                                      ),
                                      if (letter == '★')
                                        PortalFavoritesGridCard(
                                          showHeader: false,
                                          refreshToken: _favoritesRevision,
                                          onFavoritesChanged: () {
                                            if (!mounted) return;
                                            setState(() {
                                              _favorites =
                                                  PortalCatalogService.instance
                                                      .loadFavorites(
                                                _currentAccount(),
                                              );
                                            });
                                          },
                                        )
                                      else
                                        for (
                                          var i = 0;
                                          i < secItems.length;
                                          i++
                                        )
                                          _PortalEntryCard(
                                            entry: secItems[i],
                                            isFirst: i == 0,
                                            isLast: i == secItems.length - 1,
                                            isFavorite: _favorites.contains(
                                              secItems[i].stableKey,
                                            ),
                                            onTap: () => unawaited(
                                              _openEntry(secItems[i]),
                                            ),
                                            onOpenGuide:
                                                secItems[i].guideUrl.isNotEmpty
                                                    ? () => unawaited(
                                                          _openEntry(
                                                            secItems[i],
                                                            openGuide: true,
                                                          ),
                                                        )
                                                    : null,
                                            onToggleFavorite: () =>
                                                _toggleFavorite(secItems[i]),
                                          ),
                                    ],
                                  );
                                },
                              ),
                              Positioned(
                                top: 6,
                                bottom: 12,
                                right: 2,
                                child: _AlphabetIndexBar(
                                  letters: _kIndexLetters,
                                  available: availableLetters,
                                  activeLetter: _activeIndexLetter,
                                  onSelect: (letter) =>
                                      _jumpToLetter(letter, availableLetters),
                                  onEnd: () {
                                    if (_activeIndexLetter != null) {
                                      setState(() => _activeIndexLetter = null);
                                    }
                                  },
                                ),
                              ),
                              if (_activeIndexLetter != null)
                                Center(
                                  child: IgnorePointer(
                                    child: Container(
                                      width: 68,
                                      height: 68,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: colorScheme.primaryContainer
                                            .withValues(alpha: 0.94),
                                        borderRadius: BorderRadius.circular(22),
                                      ),
                                      child: Text(
                                        _activeIndexLetter!,
                                        style: TextStyle(
                                          fontSize: 28,
                                          fontWeight: FontWeight.w700,
                                          color: colorScheme.onPrimaryContainer,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _AlphabetIndexBar extends StatelessWidget {
  const _AlphabetIndexBar({
    required this.letters,
    required this.available,
    required this.activeLetter,
    required this.onSelect,
    required this.onEnd,
  });

  final List<String> letters;
  final Set<String> available;
  final String? activeLetter;
  final ValueChanged<String> onSelect;
  final VoidCallback onEnd;

  String _letterAt(double dy, double height) {
    if (height <= 0 || letters.isEmpty) return letters.first;
    final idx = (dy / height * letters.length)
        .floor()
        .clamp(0, letters.length - 1);
    return letters[idx];
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final h = constraints.maxHeight;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => onSelect(_letterAt(d.localPosition.dy, h)),
          onTapUp: (_) => onEnd(),
          onTapCancel: onEnd,
          onVerticalDragStart: (d) => onSelect(_letterAt(d.localPosition.dy, h)),
          onVerticalDragUpdate: (d) =>
              onSelect(_letterAt(d.localPosition.dy, h)),
          onVerticalDragEnd: (_) => onEnd(),
          onVerticalDragCancel: onEnd,
          child: SizedBox(
            width: 24,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final l in letters)
                  Expanded(
                    child: Center(
                      child: Text(
                        l,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: l == activeLetter || available.contains(l)
                              ? FontWeight.w700
                              : FontWeight.w400,
                          color: l == activeLetter
                              ? colorScheme.primary
                              : available.contains(l)
                                  ? colorScheme.onSurfaceVariant
                                  : colorScheme.onSurfaceVariant
                                      .withValues(alpha: 0.35),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _PortalEntryCard extends StatelessWidget {
  const _PortalEntryCard({
    required this.entry,
    required this.isFavorite,
    required this.onTap,
    required this.onToggleFavorite,
    this.isFirst = true,
    this.isLast = true,
    this.onOpenGuide,
  });

  final PortalEntry entry;
  final bool isFavorite;
  final bool isFirst;
  final bool isLast;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final VoidCallback? onOpenGuide;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final subtitle = entry.department.isNotEmpty
        ? entry.department
        : entry.sourceLabel;

    const outerRadius = Radius.circular(24);
    const innerRadius = Radius.circular(6);
    final borderRadius = BorderRadius.vertical(
      top: isFirst ? outerRadius : innerRadius,
      bottom: isLast ? outerRadius : innerRadius,
    );

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 2),
      child: Material(
        color: colorScheme.surfaceContainerLow,
        borderRadius: borderRadius,
        elevation: 0,
        child: InkWell(
          borderRadius: borderRadius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
            child: Row(
              children: [
                PortalIconView(entry: entry, size: 38),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onOpenGuide != null && !entry.isOffline)
                  IconButton(
                    tooltip: '办理指南',
                    icon: const Icon(Icons.menu_book_outlined, size: 19),
                    visualDensity: VisualDensity.compact,
                    onPressed: onOpenGuide,
                  ),
                IconButton(
                  tooltip: isFavorite ? '取消收藏' : '收藏',
                  icon: Icon(
                    isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
                    size: 21,
                    color: isFavorite
                        ? Colors.amber.shade700
                        : colorScheme.onSurfaceVariant,
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: onToggleFavorite,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
