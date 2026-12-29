/// 首页课表下方的「校园服务」收藏网格（数智人大远端收藏优先、与本地收藏并存，最多 50 个）。
library;

import 'dart:async';
import 'portal_shortcut.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:grademonitor/backend/auth/cas_login.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/service/portal/portal_catalog_service.dart';
import 'package:grademonitor/backend/service/portal/portal_models.dart';
import 'package:grademonitor/backend/service/portal/portal_webview_service.dart';
import 'package:grademonitor/providers/settings_provider.dart';
import 'package:grademonitor/views/navigation/app_navigation.dart';
import 'package:grademonitor/views/portal/portal_icon_view.dart';
import 'package:grademonitor/views/portal/portal_page.dart';
import 'package:grademonitor/views/portal/portal_webview_page.dart';

const int kMaxHomePortalFavorites = 50;

const List<String> _kPickerLetters = <String>[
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

class PortalFavoritesGridCard extends ConsumerStatefulWidget {
  const PortalFavoritesGridCard({
    super.key,
    this.maxCount = kMaxHomePortalFavorites,
    this.showHeader = true,
    this.refreshToken = 0,
    this.onFavoritesChanged,
  });

  final int maxCount;
  final bool showHeader;
  final int refreshToken;
  final VoidCallback? onFavoritesChanged;

  @override
  ConsumerState<PortalFavoritesGridCard> createState() =>
      _PortalFavoritesGridCardState();
}

class _PortalFavoritesGridCardState
    extends ConsumerState<PortalFavoritesGridCard> {
  List<PortalEntry> _allAllowed = const <PortalEntry>[];
  List<PortalEntry> _favoritesList = const <PortalEntry>[];
  Set<String> _favoriteKeys = <String>{};
  String _loadedAccount = '';
  bool _loading = true;
  bool _syncingRemote = false;
  Map<String, PortalShortcut> _shortcuts = {};
  PortalShortcut _shortcut(PortalEntry entry) =>
      _shortcuts[entry.stableKey] ?? const PortalShortcut();
  String _label(PortalEntry entry) =>
      _shortcut(entry).label.isEmpty ? entry.name : _shortcut(entry).label;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  @override
  void didUpdateWidget(covariant PortalFavoritesGridCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final account = ref.read(settingsProvider).username.trim();
    final snap = await PortalCatalogService.instance.loadSnapshot(
      account: account,
    );
    final favs = PortalCatalogService.instance.loadFavorites(account);

    final allowed = snap.items.where((e) {
      return !e.defaultHidden &&
          !e.isExplicitlyDenied &&
          !e.isExcludedFromUndergrad &&
          !e.isMergedDuplicate &&
          e.primaryUrl.isNotEmpty;
    }).toList();

    final byKey = <String, PortalEntry>{
      for (final e in allowed) e.stableKey: e,
    };
    final favList = <PortalEntry>[
      for (final key in PortalCatalogService.instance.homeKeys(account, favs))
        if (byKey[key] case final entry?) entry,
    ].take(widget.maxCount).toList();

    final shortcuts = await PortalShortcut.load(
      account,
    ).catchError((_) => <String, PortalShortcut>{});
    if (!mounted || ref.read(settingsProvider).username.trim() != account)
      return;
    setState(() {
      _shortcuts = shortcuts;
      _loadedAccount = account;
      _allAllowed = allowed;
      _favoriteKeys = favs;
      _favoritesList = favList;
      _loading = false;
    });
  }

  Future<void> _refreshFavorites() async {
    final account = ref.read(settingsProvider).username.trim();
    if (_syncingRemote || account.isEmpty || account != _loadedAccount) return;
    setState(() => _syncingRemote = true);
    final session = CasLogin.newSession();
    try {
      final snap = await PortalCatalogService.instance.loadSnapshot(
        account: account,
      );
      if (!mounted || ref.read(settingsProvider).username.trim() != account)
        return;
      SessionStore.loadSession(session);
      final resp = await session.get(
        PortalCatalogService.remoteFavoritesEndpoint,
        timeout: const Duration(seconds: 15),
      );
      if (!mounted || ref.read(settingsProvider).username.trim() != account)
        return;
      if (!resp.ok) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('暂时无法连接数智人大，已保留缓存的收藏')));
        }
        return;
      }
      final remoteApps = PortalCatalogService.parseFavoriteAppList(resp.text);
      final matched = PortalCatalogService.matchRemoteFavorites(
        snap.items,
        remoteApps,
      );
      if (matched.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('未获取到新的收藏列表，已保留缓存的收藏')));
        }
        return;
      }
      final merged = await PortalCatalogService.instance.applyRemoteFavorites(
        account: account,
        remoteFavorites: matched,
      );
      if (!mounted || ref.read(settingsProvider).username.trim() != account) {
        return;
      }
      final byKey = <String, PortalEntry>{
        for (final e in _allAllowed) e.stableKey: e,
      };
      final favList = <PortalEntry>[
        for (final key in PortalCatalogService.instance.homeKeys(
          account,
          merged,
        ))
          if (byKey[key] case final entry?) entry,
      ].take(widget.maxCount).toList();
      setState(() {
        _favoriteKeys = merged;
        _favoritesList = favList;
      });
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已同步数智人大收藏')));
      }
    } catch (_) {
      // 断网或偶发错误时保留本地缓存的旧配置，不覆盖现有收藏。
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('同步失败，已保留缓存的收藏')));
      }
    } finally {
      session.close();
      if (mounted) {
        setState(() => _syncingRemote = false);
      } else {
        _syncingRemote = false;
      }
    }
  }

  Future<void> _openPicker() async {
    final account = ref.read(settingsProvider).username.trim();
    final sessionGen = PortalWebViewService.instance.generation;
    if (account.isEmpty) return;
    final result = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => _PortalFavoritePickerSheet(
        items: _allAllowed,
        initialSelected: _favoriteKeys,
        maxCount: widget.maxCount,
      ),
    );
    if (!mounted ||
        result == null ||
        account != ref.read(settingsProvider).username.trim() ||
        sessionGen != PortalWebViewService.instance.generation) {
      return;
    }
    PortalCatalogService.instance.saveFavorites(account, result);
    widget.onFavoritesChanged?.call();
    if (mounted) await _load();
  }

  Future<void> _showEntryActions(PortalEntry entry) async {
    final owner = _loadedAccount;
    unawaited(HapticFeedback.mediumImpact());
    final colorScheme = Theme.of(context).colorScheme;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  _shortcut(entry).render(entry, 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _label(entry),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          entry.department.isNotEmpty
                              ? entry.department
                              : entry.sourceLabel,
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
                ],
              ),
              const SizedBox(height: 12),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                leading: const Icon(Icons.edit_outlined),
                title: const Text('编辑快捷服务'),
                onTap: () => Navigator.of(ctx).pop('edit'),
              ),
              ListTile(
                leading: const Icon(Icons.checklist_rounded),
                title: const Text('管理收藏'),
                onTap: () => Navigator.of(ctx).pop('manage'),
              ),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: colorScheme.error,
                ),
                title: Text(
                  '从首页移除',
                  style: TextStyle(color: colorScheme.error),
                ),
                onTap: () => Navigator.of(ctx).pop('delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (owner.isEmpty || owner != ref.read(settingsProvider).username.trim())
      return;
    if (action == 'edit') {
      final draft = await showDialog<PortalShortcut>(
        context: context,
        builder: (_) => ShortcutEditor(entry: entry, initial: _shortcut(entry)),
      );
      if (!mounted ||
          draft == null ||
          owner != ref.read(settingsProvider).username.trim())
        return;
      try {
        final saved = await draft.save(owner, entry.stableKey);
        if (mounted && owner == _loadedAccount)
          setState(() => _shortcuts = saved);
      } catch (_) {
        if (mounted)
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('快捷服务保存失败')));
      }
    } else if (action == 'manage') {
      await _openPicker();
    } else if (action == 'delete') {
      final account = ref.read(settingsProvider).username.trim();
      PortalCatalogService.instance.toggleFavorite(account, entry.stableKey);
      widget.onFavoritesChanged?.call();
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已移除「${entry.name}」')));
      }
    }
  }

  Future<void> _openEntry(PortalEntry entry) async {
    final targetUrl = entry.primaryUrl;
    if (targetUrl.isEmpty) return;

    final decision = PortalUrlPolicy.evaluate(targetUrl);
    if (decision == PortalNavigationDecision.promptExternal) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('打开外部网站'),
          content: Text(
            '「${entry.name}」位于校外域名：\n${PortalUrlPolicy.displayHost(targetUrl)}\n\n'
            '是否使用系统浏览器打开？',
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
          account: ref.read(settingsProvider).username.trim(),
          isGuide: entry.isOffline,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(settingsProvider).username.trim();
    if (!_loading && account != _loadedAccount) {
      Future.microtask(_load);
    }

    final colorScheme = Theme.of(context).colorScheme;
    final showAddTile = _favoritesList.length < widget.maxCount;
    final tileCount = _favoritesList.length + (showAddTile ? 1 : 0);

    final card = Material(
      color: colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(child: CircularProgressIndicator()),
              )
            : GridView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: tileCount,
                gridDelegate:
                    const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 4,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 6,
                      childAspectRatio: 0.86,
                    ),
                itemBuilder: (context, index) {
                      if (index == _favoritesList.length) {
                        return InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => unawaited(_openPicker()),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 4,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.start,
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: colorScheme.surfaceContainerHighest
                                        .withValues(alpha: 0.5),
                                    borderRadius: BorderRadius.circular(11),
                                  ),
                                  child: Icon(
                                    Icons.add_rounded,
                                    size: 24,
                                    color: colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '添加服务',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }

                      final entry = _favoritesList[index];
                      final tile = InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => unawaited(_openEntry(entry)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 4,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.start,
                            children: [
                              _shortcut(entry).render(entry, 44),
                              const SizedBox(height: 6),
                              Text(
                                _label(entry),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.15,
                                  color: colorScheme.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                      return DragTarget<String>(
                        key: ValueKey(entry.stableKey),
                        onWillAcceptWithDetails: (d) =>
                            d.data != entry.stableKey,
                        onAcceptWithDetails: (d) {
                          if (account !=
                                  ref.read(settingsProvider).username.trim() ||
                              account != _loadedAccount)
                            return;
                          final list = [..._favoritesList];
                          final from = list.indexWhere(
                            (e) => e.stableKey == d.data,
                          );
                          final to = list.indexWhere(
                            (e) => e.stableKey == entry.stableKey,
                          );
                          if (from < 0 || to < 0 || from == to) return;
                          list.insert(to, list.removeAt(from));
                          PortalCatalogService.instance.saveHomeOrder(account, [
                            for (final e in list) e.stableKey,
                          ]);
                          setState(() => _favoritesList = list);
                        },
                        builder: (context, candidates, rejected) =>
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 140),
                              decoration: BoxDecoration(
                                color: candidates.isEmpty
                                    ? Colors.transparent
                                    : colorScheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: LongPressDraggable<String>(
                                data: entry.stableKey,
                                maxSimultaneousDrags: 1,
                                dragAnchorStrategy: (drag, context, position) {
                                  _dragOrigin = position;
                                  _moved = false;
                                  return const Offset(26, 26);
                                },
                                onDragUpdate: (d) {
                                  if ((d.globalPosition - _dragOrigin)
                                          .distance >
                                      10)
                                    _moved = true;
                                },
                                onDragEnd: (d) {
                                  if (!_moved &&
                                      !d.wasAccepted &&
                                      mounted &&
                                      account ==
                                          ref
                                              .read(settingsProvider)
                                              .username
                                              .trim()) {
                                    unawaited(_showEntryActions(entry));
                                  }
                                },
                                feedback: _shortcut(entry).render(entry, 52),
                                childWhenDragging: Opacity(
                                  opacity: 0.3,
                                  child: tile,
                                ),
                                child: tile,
                              ),
                            ),
                      );
                    },
                  ),
          ),
        );

    if (!widget.showHeader) return card;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '校园服务',
                style: TextStyle(
                  height: 1,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: '刷新数智人大收藏',
                alignment: Alignment.center,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                icon: _syncingRemote
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.refresh_rounded,
                        size: 18,
                        color: colorScheme.onSurfaceVariant,
                      ),
                onPressed: _syncingRemote || _loading
                    ? null
                    : _refreshFavorites,
              ),
              const Spacer(),
              TextButton(
                onPressed: _loading
                    ? null
                    : () async {
                        if (AppNavigation.navigateTo(NavDestination.services)) {
                          return;
                        }
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => const PortalPage(embedded: true),
                          ),
                        );
                        if (mounted) unawaited(_load());
                      },
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                child: const Text('全部服务'),
              ),
            ],
          ),
        ),
        card,
      ],
    );
  }

  Offset _dragOrigin = Offset.zero;
  bool _moved = false;
}

class _PortalFavoritePickerSheet extends StatefulWidget {
  const _PortalFavoritePickerSheet({
    required this.items,
    required this.initialSelected,
    required this.maxCount,
  });

  final List<PortalEntry> items;
  final Set<String> initialSelected;
  final int maxCount;

  @override
  State<_PortalFavoritePickerSheet> createState() =>
      _PortalFavoritePickerSheetState();
}

class _PortalFavoritePickerSheetState
    extends State<_PortalFavoritePickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _sectionKeys = <String, GlobalKey>{};
  late Set<String> _selected;
  String _query = '';
  String? _activeLetter;

  @override
  void initState() {
    super.initState();
    _selected = Set<String>.from(widget.initialSelected);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  List<(String, List<PortalEntry>)> _buildSections() {
    final q = _query.trim().toLowerCase();
    final filtered = widget.items.where((item) {
      if (q.isEmpty) return true;
      return item.name.toLowerCase().contains(q) ||
          item.department.toLowerCase().contains(q) ||
          item.category.toLowerCase().contains(q);
    }).toList();

    final byLetter = <String, List<PortalEntry>>{};
    for (final item in filtered) {
      final raw = item.sortInitial.toUpperCase();
      final key =
          (raw.length == 1 &&
              raw.codeUnitAt(0) >= 65 &&
              raw.codeUnitAt(0) <= 90)
          ? raw
          : '#';
      byLetter.putIfAbsent(key, () => <PortalEntry>[]).add(item);
    }

    final sections = <(String, List<PortalEntry>)>[];
    for (final letter in _kPickerLetters) {
      final list = byLetter[letter];
      if (list != null && list.isNotEmpty) {
        list.sort((a, b) => a.name.compareTo(b.name));
        sections.add((letter, list));
      }
    }
    return sections;
  }

  void _toggle(PortalEntry entry) {
    setState(() {
      if (_selected.contains(entry.stableKey)) {
        _selected.remove(entry.stableKey);
      } else if (_selected.length < widget.maxCount) {
        _selected.add(entry.stableKey);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('首页最多支持收藏 ${widget.maxCount} 个服务')),
        );
      }
    });
  }

  void _jumpToLetter(String letter, Set<String> available) {
    if (_activeLetter != letter) {
      setState(() => _activeLetter = letter);
      HapticFeedback.selectionClick();
    }
    if (!available.contains(letter)) return;
    final ctx = _sectionKeys[letter]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 120),
        alignment: 0.0,
      );
      return;
    }
    final ordered = _kPickerLetters.where(available.contains).toList();
    final idx = ordered.indexOf(letter);
    if (idx >= 0 && _scrollController.hasClients) {
      final max = _scrollController.position.maxScrollExtent;
      final target = ordered.length <= 1
          ? 0.0
          : (max * idx / (ordered.length - 1)).clamp(0.0, max);
      _scrollController.jumpTo(target);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final retry = _sectionKeys[letter]?.currentContext;
        if (retry != null && mounted) {
          Scrollable.ensureVisible(retry, alignment: 0.0);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final sections = _buildSections();
    final available = sections.map((s) => s.$1).toSet();

    return FractionallySizedBox(
      heightFactor: 0.88,
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: colorScheme.outlineVariant,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                Text(
                  '选择常用服务',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onSurface,
                  ),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(_selected),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  child: const Text('完成'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: '搜索服务名称或部门',
                filled: true,
                fillColor: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.65,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
            ),
          ),
          Expanded(
            child: sections.isEmpty
                ? Center(
                    child: Text(
                      '未找到匹配的服务',
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    ),
                  )
                : Stack(
                    children: [
                      ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(12, 4, 30, 24),
                        itemCount: sections.length,
                        itemBuilder: (context, index) {
                          final (letter, list) = sections[index];
                          final key = _sectionKeys.putIfAbsent(
                            letter,
                            () => GlobalKey(),
                          );
                          return Column(
                            key: key,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  12,
                                  4,
                                ),
                                child: Text(
                                  letter,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: colorScheme.primary,
                                  ),
                                ),
                              ),
                              for (final entry in list)
                                CheckboxListTile(
                                  value: _selected.contains(entry.stableKey),
                                  onChanged: (_) => _toggle(entry),
                                  dense: true,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                  secondary: PortalIconView(
                                    entry: entry,
                                    size: 34,
                                  ),
                                  title: Text(
                                    entry.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  subtitle: Text(
                                    entry.department.isNotEmpty
                                        ? entry.department
                                        : entry.sourceLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                      Positioned(
                        top: 4,
                        bottom: 8,
                        right: 2,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final h = constraints.maxHeight;
                            String pick(double dy) {
                              if (h <= 0) return _kPickerLetters.first;
                              final i = (dy / h * _kPickerLetters.length)
                                  .floor()
                                  .clamp(0, _kPickerLetters.length - 1);
                              return _kPickerLetters[i];
                            }

                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapDown: (d) => _jumpToLetter(
                                pick(d.localPosition.dy),
                                available,
                              ),
                              onTapUp: (_) =>
                                  setState(() => _activeLetter = null),
                              onVerticalDragUpdate: (d) => _jumpToLetter(
                                pick(d.localPosition.dy),
                                available,
                              ),
                              onVerticalDragEnd: (_) =>
                                  setState(() => _activeLetter = null),
                              child: SizedBox(
                                width: 22,
                                child: Column(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceEvenly,
                                  children: [
                                    for (final l in _kPickerLetters)
                                      Expanded(
                                        child: Center(
                                          child: Text(
                                            l,
                                            style: TextStyle(
                                              fontSize: 9,
                                              fontWeight:
                                                  l == _activeLetter ||
                                                      available.contains(l)
                                                  ? FontWeight.w700
                                                  : FontWeight.w400,
                                              color: l == _activeLetter
                                                  ? colorScheme.primary
                                                  : available.contains(l)
                                                  ? colorScheme.onSurfaceVariant
                                                  : colorScheme.onSurfaceVariant
                                                        .withValues(
                                                          alpha: 0.35,
                                                        ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
