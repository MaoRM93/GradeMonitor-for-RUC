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
import 'package:grademonitor/providers/settings_provider.dart';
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
  String _loadedAccount = '';
  String? _activeIndexLetter;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadAndSync);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  String _currentAccount() => ref.read(settingsProvider).username.trim();

  Future<void> _loadAndSync() async {
    final account = _currentAccount();
    final snap = await PortalCatalogService.instance.loadSnapshot(
      account: account,
    );
    final favs = PortalCatalogService.instance.loadFavorites(account);
    if (!mounted) return;
    setState(() {
      _loadedAccount = account;
      _snapshot = snap;
      _favorites = favs;
      _loading = false;
    });
    unawaited(_syncPermissionsSilently(account));
  }

  Future<void> _syncPermissionsSilently(String account) async {
    if (_refreshing) return;
    if (mounted) {
      setState(() => _refreshing = true);
    } else {
      _refreshing = true;
    }
    final session = CasLogin.newSession();
    try {
      SessionStore.loadSession(session);
      final updated = await PortalCatalogService.instance.refreshFromSession(
        account: account,
        session: session,
      );
      if (!mounted || _currentAccount() != account) return;
      final favs = PortalCatalogService.instance.loadFavorites(account);
      setState(() {
        _snapshot = updated;
        _favorites = favs;
      });
    } catch (_) {
      // 静默失败，保留本地已核验快照。
    } finally {
      session.close();
      if (mounted) {
        setState(() => _refreshing = false);
      } else {
        _refreshing = false;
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
    setState(() => _favorites = updated);
  }

  List<PortalEntry> _filteredItems() {
    final all = _snapshot?.items ?? const <PortalEntry>[];
    final q = _query.trim().toLowerCase();
    return all.where((item) {
      if (item.defaultHidden ||
          item.isExplicitlyDenied ||
          item.isExcludedFromUndergrad ||
          item.isMergedDuplicate) {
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
    if (favItems.isNotEmpty) {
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
    final account = ref.watch(settingsProvider).username.trim();
    if (!_loading && account != _loadedAccount) {
      Future.microtask(_loadAndSync);
    }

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
                                controller: _scrollController,
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  4,
                                  34,
                                  28,
                                ),
                                itemCount: sections.length,
                                itemBuilder: (context, index) {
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
                                      for (final entry in secItems)
                                        _PortalEntryCard(
                                          entry: entry,
                                          isFavorite: _favorites.contains(
                                            entry.stableKey,
                                          ),
                                          onTap: () =>
                                              unawaited(_openEntry(entry)),
                                          onOpenGuide: entry.guideUrl.isNotEmpty
                                              ? () => unawaited(
                                                    _openEntry(
                                                      entry,
                                                      openGuide: true,
                                                    ),
                                                  )
                                              : null,
                                          onToggleFavorite: () =>
                                              _toggleFavorite(entry),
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
    this.onOpenGuide,
  });

  final PortalEntry entry;
  final bool isFavorite;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final VoidCallback? onOpenGuide;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final subtitle = entry.department.isNotEmpty
        ? entry.department
        : entry.sourceLabel;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.5),
      child: Material(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        elevation: 0,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
            child: Row(
              children: [
                PortalIconView(entry: entry, size: 44),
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
