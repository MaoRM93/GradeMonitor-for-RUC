import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/auth/unified_auth_service.dart';
import '../backend/service/career_lectures/career_lecture_models.dart';
import '../backend/service/career_lectures/career_lecture_service.dart';

/// 全局仅提供客户端；构造时不发请求，也不读取学务/教务账号或令牌。
final careerLectureServiceProvider = Provider<CareerLectureService>((ref) {
  final service = CareerLectureService(
    readToken: UnifiedAuthService.instance.career.currentToken,
  );
  ref.onDispose(service.close);
  return service;
});

/// 当前会话的列表、搜索词与分页状态。测试可覆盖服务或整个控制器。
final careerLectureControllerProvider =
    StateNotifierProvider<CareerLectureController, CareerLectureState>((ref) {
      return CareerLectureController(
        service: ref.watch(careerLectureServiceProvider),
      );
    });

class CareerLectureState {
  const CareerLectureState({
    this.records = const <CareerLecture>[],
    this.totalCount = 0,
    this.keyword = '',
    this.page = 0,
    this.hasMore = false,
    this.loading = false,
    this.refreshing = false,
    this.loadingMore = false,
    this.moreLoadFailed = false,
    this.error,
  });
  final List<CareerLecture> records;
  final int totalCount;
  final String keyword;
  final int page;
  final bool hasMore;
  final bool loading;
  final bool refreshing;
  final bool loadingMore;

  /// 下一页失败时重试继续加载该页，而不是清空已经加载的结果。
  final bool moreLoadFailed;
  final CareerLectureFailure? error;
  bool get hasData => records.isNotEmpty;
  bool get busy => loading || refreshing || loadingMore;
  CareerLectureState copyWith({
    bool? loading,
    bool? refreshing,
    bool? loadingMore,
    bool? moreLoadFailed,
    bool? hasMore,
    bool clearError = false,
  }) => CareerLectureState(
    records: records,
    totalCount: totalCount,
    keyword: keyword,
    page: page,
    hasMore: hasMore ?? this.hasMore,
    loading: loading ?? this.loading,
    refreshing: refreshing ?? this.refreshing,
    loadingMore: loadingMore ?? this.loadingMore,
    moreLoadFailed: moreLoadFailed ?? this.moreLoadFailed,
    error: clearError ? null : error,
  );
}

/// 当前页、搜索词与分页结果属于同一个控制器。epoch 使旧搜索或旧分页响应失效。
class CareerLectureController extends StateNotifier<CareerLectureState> {
  CareerLectureController({required this.service, this.pageSize = 6})
    : super(const CareerLectureState());
  final CareerLectureService service;
  final int pageSize;
  int _epoch = 0;
  bool _started = false;
  bool _disposed = false;
  final _ControllerListenable _listenable = _ControllerListenable();
  ChangeNotifier get listenable => _listenable;

  /// 只读当前状态，供页面监听时读取，避免访问受保护的 [state] 写入入口。
  CareerLectureState get current => state;
  void _emit(CareerLectureState next) {
    if (_disposed) return;
    state = next;
    _listenable.notifyChanged();
  }

  void enter() {
    if (service.readToken == null) return ensureLoaded();
    _started = true;
    _emit(CareerLectureState(keyword: state.keyword, loading: true));
    unawaited(_firstPage());
  }

  void ensureLoaded() {
    if (_started) {
      if (!state.busy &&
          state.error?.kind == CareerLectureFailureKind.network) {
        unawaited(retry());
      }
      return;
    }
    _started = true;
    unawaited(_firstPage());
  }

  void search(String value) {
    _started = true;
    final keyword = value.trim();
    if (keyword == state.keyword && state.page > 0 && !state.loading) {
      unawaited(_firstPage());
      return;
    }
    _epoch++;
    _emit(
      CareerLectureState(keyword: keyword, loading: true, refreshing: false),
    );
    unawaited(_firstPage());
  }

  Future<void> retry() {
    if (state.moreLoadFailed && state.hasMore && state.page > 0) {
      return loadMore();
    }
    return _firstPage();
  }

  Future<void> refresh() async {
    _started = true;
    if (state.loading || state.refreshing) return;
    await _firstPage();
  }

  Future<void> _firstPage() async {
    final epoch = ++_epoch;
    final keyword = state.keyword;
    final keepData = state.records.isNotEmpty;
    _emit(
      state.copyWith(
        loading: !keepData,
        refreshing: keepData,
        loadingMore: false,
        moreLoadFailed: false,
        clearError: true,
        hasMore: keepData ? state.hasMore : false,
      ),
    );
    try {
      final result = await service.fetchList(
        current: 1,
        size: pageSize,
        search: keyword,
      );
      if (_disposed || epoch != _epoch) return;
      final seen = <String>{};
      final rows = result.records
          .where((r) => seen.add(r.id))
          .toList(growable: false);
      final total = result.total < rows.length ? rows.length : result.total;
      _emit(
        CareerLectureState(
          records: rows,
          totalCount: total,
          keyword: keyword,
          page: 1,
          hasMore: rows.isNotEmpty && rows.length < total,
        ),
      );
      unawaited(service.preloadPosters(rows.map((r) => r.posterUrl)));
    } on CareerLectureFailure catch (failure) {
      if (_disposed || epoch != _epoch) return;
      if (service.readToken != null) {
        _emit(CareerLectureState(keyword: state.keyword, error: failure));
        return;
      }
      _emit(
        CareerLectureState(
          records: keepData ? state.records : const [],
          totalCount: keepData ? state.totalCount : 0,
          keyword: keyword,
          page: keepData ? state.page : 0,
          hasMore: keepData ? state.hasMore : false,
          error: failure,
        ),
      );
    } catch (_) {
      if (_disposed || epoch != _epoch) return;
      _emit(
        CareerLectureState(
          records: keepData ? state.records : const [],
          totalCount: keepData ? state.totalCount : 0,
          keyword: keyword,
          page: keepData ? state.page : 0,
          hasMore: keepData ? state.hasMore : false,
          error: const CareerLectureFailure(
            CareerLectureFailureKind.unavailable,
          ),
        ),
      );
    }
  }

  Future<void> loadMore() async {
    if (state.busy || !state.hasMore || state.page == 0) return;
    final epoch = _epoch;
    final keyword = state.keyword;
    final next = state.page + 1;
    _emit(
      state.copyWith(
        loadingMore: true,
        moreLoadFailed: false,
        clearError: true,
      ),
    );
    try {
      final result = await service.fetchList(
        current: next,
        size: pageSize,
        search: keyword,
      );
      if (_disposed || epoch != _epoch) return;
      final seen = state.records.map((r) => r.id).toSet();
      final appended = [
        ...state.records,
        ...result.records.where((r) => seen.add(r.id)),
      ];
      final total = result.total < appended.length
          ? appended.length
          : result.total;
      _emit(
        CareerLectureState(
          records: appended,
          totalCount: total,
          keyword: keyword,
          page: next,
          hasMore: result.records.isNotEmpty && appended.length < total,
        ),
      );
      unawaited(service.preloadPosters(result.records.map((r) => r.posterUrl)));
    } on CareerLectureFailure catch (failure) {
      if (_disposed || epoch != _epoch) return;
      if (service.readToken != null) {
        _emit(CareerLectureState(keyword: state.keyword, error: failure));
        return;
      }
      _emit(
        CareerLectureState(
          records: state.records,
          totalCount: state.totalCount,
          keyword: keyword,
          page: state.page,
          hasMore: state.hasMore,
          moreLoadFailed: true,
          error: failure,
        ),
      );
    } catch (_) {
      if (_disposed || epoch != _epoch) return;
      _emit(
        CareerLectureState(
          records: state.records,
          totalCount: state.totalCount,
          keyword: keyword,
          page: state.page,
          hasMore: state.hasMore,
          moreLoadFailed: true,
          error: const CareerLectureFailure(
            CareerLectureFailureKind.unavailable,
          ),
        ),
      );
    }
  }

  /// 当前详情只影响本次打开的活动；匿名不可读时不改写列表，也不尝试登录。
  Future<CareerLecture> loadDetail(CareerLecture listed) async {
    final detail = await service.fetchDetail(listed.id);
    return detail.withFallback(listed);
  }

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    _listenable.dispose();
    super.dispose();
  }
}

class _ControllerListenable extends ChangeNotifier {
  void notifyChanged() => notifyListeners();
  @override
  void dispose() {
    // StateNotifier 自身也持有 listenable，必须等控制器释放后再关闭通知器。
    super.dispose();
  }
}
