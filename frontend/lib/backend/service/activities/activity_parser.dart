import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'dart:convert';

import 'activity_models.dart';
import 'activity_time.dart';
import 'activity_transport.dart';

/// 官网页内 HTML 清洗，剥离脚本、事件属性与可交互内容，仅保留带 https 图片的受限富文本。
const Set<String> _blockedTags = {
  'script', 'style', 'iframe', 'object', 'embed', 'form', 'input',
  'button', 'textarea', 'select', 'link', 'meta', 'base', 'svg',
  'video', 'audio', 'canvas', 'template', 'noscript',
};

const Set<String> _allowedTags = {
  'p', 'br', 'div', 'span', 'strong', 'b', 'em', 'i', 'u', 's',
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'li', 'blockquote',
  'table', 'thead', 'tbody', 'tr', 'td', 'th', 'img', 'a', 'sub', 'sup',
  'hr', 'figure', 'figcaption', 'section', 'article', 'font', 'center',
};

const Set<String> _voidTags = {'br', 'hr', 'img'};

/// 仅允许 https 图片地址；协议相对地址补全为 https。
String? sanitizeImageUrl(String? raw) {
  if (raw == null) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('//')) {
    final uri = Uri.tryParse('https:$s');
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.host == 'xwzx.ruc.edu.cn' || uri.host.endsWith('.ruc.edu.cn')) {
      return uri.toString();
    }
    return null;
  }
  final parsed = Uri.tryParse(s);
  if (parsed == null || parsed.host.isEmpty) return null;
  final official = parsed.host == 'xwzx.ruc.edu.cn' || parsed.host.endsWith('.ruc.edu.cn');
  if (!official) return null;
  if (parsed.scheme == 'https') return parsed.toString();
  if (parsed.scheme == 'http') return parsed.replace(scheme: 'https').toString();
  return null;
}

bool _isSafeHref(String? raw) {
  if (raw == null) return false;
  final s = raw.trim();
  if (s.isEmpty) return false;
  final uri = Uri.tryParse(s);
  if (uri == null) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme == 'http') return false;
  return s.startsWith('/') || s.startsWith('#');
}

/// 清洗 HTML 为可安全渲染的字符串（仅白名单标签），去除全部属性（链接 href 仅保留安全值）。
String sanitizeActivityHtml(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  final fragment = html.parseFragment(raw);
  final out = StringBuffer();
  void walk(dom.Node node) {
    if (node is dom.Text) {
      out.write(const HtmlEscape().convert(node.text));
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName?.toLowerCase() ?? '';
    if (_blockedTags.contains(tag)) return;
    if (!_allowedTags.contains(tag)) {
      for (final child in node.nodes) {
        walk(child);
      }
      return;
    }
    if (tag == 'img') {
      final src = sanitizeImageUrl(node.attributes['src']);
      if (src != null) {
        out.write('<img src="${const HtmlEscape(HtmlEscapeMode.attribute).convert(src)}">');
      }
      return;
    }
    if (tag == 'a') {
      final href = node.attributes['href'];
      if (_isSafeHref(href)) {
        out.write('<a href="${const HtmlEscape(HtmlEscapeMode.attribute).convert(href!.trim())}">');
        for (final child in node.nodes) {
          walk(child);
        }
        out.write('</a>');
      } else {
        for (final child in node.nodes) {
          walk(child);
        }
      }
      return;
    }
    if (_voidTags.contains(tag)) {
      out.write('<$tag>');
      return;
    }
    out.write('<$tag>');
    for (final child in node.nodes) {
      walk(child);
    }
    out.write('</$tag>');
  }
  for (final n in fragment.nodes) {
    walk(n);
  }
  return out.toString();
}

/// 剥离所有标签并还原实体（清洗后文本）。块级标签与换行转为换行，表格单元转为空格。
String stripActivityHtml(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  final fragment = html.parseFragment(raw);
  final out = StringBuffer();
  for (final n in fragment.nodes) {
    _stripNode(n, out);
  }
  return _tidyText(out.toString());
}

void _stripNode(dom.Node node, StringBuffer out) {
  if (node is dom.Text) {
    out.write(node.text);
    return;
  }
  if (node is! dom.Element) return;
  final tag = node.localName?.toLowerCase() ?? '';
  if (_blockedTags.contains(tag)) return;
  final blockLike = const {'p', 'div', 'br', 'li', 'tr', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'blockquote', 'section'}.contains(tag);
  if (blockLike) out.write('\n');
  for (final child in node.nodes) {
    _stripNode(child, out);
  }
  if (blockLike) out.write('\n');
  if (tag == 'td' || tag == 'th') out.write(' ');
}

String _tidyText(String raw) {
  return raw
      .replaceAll('\u00a0', ' ')
      .replaceAll('\r\n', '\n')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .split('\n')
      .map((l) => l.trim())
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

/// 文本版清洗：把正文截为纯文本用于卡片与摘要。
String activityPlainText(String? htmlOrText) => stripActivityHtml(htmlOrText);

/// 可靠人数正则；必须先用 [stripActivityHtml] 洗掉 HTML 后匹配。
final RegExp activityRemainderPattern = RegExp(r'已有\s*(\d+)\s*人报名[，,]\s*剩余\s*(\d+)\s*个报名名额');

/// 从文案中提取 (已报人数, 剩余名额)；不匹配返回 null，绝不由 allowednum 猜测。
({int registered, int remainder})? parseActivityCounts(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final plain = stripActivityHtml(raw);
  final m = activityRemainderPattern.firstMatch(plain);
  if (m == null) return null;
  final registered = int.tryParse(m[1]!);
  final remainder = int.tryParse(m[2]!);
  if (registered == null || remainder == null) return null;
  return (registered: registered, remainder: remainder);
}

/// 从列表项的进度文案提取人数（不视为报名状态）。
int? _countFromProgress(String? raw) => parseActivityCounts(raw)?.registered;

String _str(Map<dynamic, dynamic> m, List<String> keys) {
  for (final k in keys) {
    final v = m[k];
    if (v != null) {
      final s = v.toString().trim();
      if (s.isNotEmpty && s != 'null') return s;
    }
  }
  return '';
}

double? _double(Map<dynamic, dynamic> m, List<String> keys) {
  for (final k in keys) {
    final v = m[k];
    if (v == null) continue;
    if (v is num) return v.toDouble();
    final parsed = double.tryParse(v.toString().replaceAll('分', '').trim());
    if (parsed != null) return parsed;
  }
  return null;
}

int? _int(Map<dynamic, dynamic> m, List<String> keys) {
  for (final k in keys) {
    final v = m[k];
    if (v == null) continue;
    if (v is int) return v;
    final parsed = int.tryParse(v.toString().trim());
    if (parsed != null) return parsed;
  }
  return null;
}

String _cleanText(String? raw) => _tidyText(stripActivityHtml(raw));

String _sponsorText(Map<dynamic, dynamic> raw) {
  String names(Object? value) {
    if (value is List) {
      return value.map(names).where((name) => name.isNotEmpty).toSet().join('、');
    }
    if (value is Map) return _cleanText(_str(value, ['gname', 'name', 'title']));
    return value is String ? _cleanText(value) : '';
  }

  for (final key in ['sponsors', 'organizer', 'zhuban']) {
    final name = names(raw[key]);
    if (name.isNotEmpty) return name;
  }
  return '';
}

/// 判断活动总体状态（start/end 均为 UTC）。
ActivityStatus inferActivityStatus(DateTime? start, DateTime? end, DateTime nowUtc) {
  if (start == null && end == null) return ActivityStatus.unknown;
  if (start != null && nowUtc.isBefore(start)) return ActivityStatus.upcoming;
  if (end != null && nowUtc.isAfter(end)) return ActivityStatus.ended;
  if (start != null && end == null) return ActivityStatus.ongoing;
  if (start == null && end != null && nowUtc.isAfter(end)) return ActivityStatus.ended;
  return ActivityStatus.ongoing;
}

/// 由 code、msg 与 regist 判断报名状态。
/// code: 1 已满、2 可报名、3 已报名；非典型保留未开放/已截止/无资格/候补/未知。
RegistrationState inferRegistrationState({
  dynamic code,
  String? msg,
  dynamic regist,
  bool alreadyRegistered = false,
  DateTime? registrationStart,
  DateTime? registrationEnd,
  DateTime? now,
}) {
  final text = _cleanText(msg);
  final codes = _int(<String, dynamic>{'code': code}, ['code']);
  final reg = regist?.toString().trim().toLowerCase() ?? '';
  final regTrue = alreadyRegistered || reg == '1' || reg == 'true';
  // 候选与排队文本优先保留，避免把候补判为已报名或可报名。
  if (text.contains('候补') || text.contains('排队')) {
    return RegistrationState.waitlisted;
  }
  if (text.contains('无资格') || text.contains('没有资格') || text.contains('不符合') || text.contains('仅限') || text.contains('限本院') || text.contains('权限不足') || text.contains('不在报名范围') || text.contains('无报名资格')) {
    return RegistrationState.restricted;
  }
  if (codes == 3 || regTrue) return RegistrationState.registered;
  if (codes == 1 || text.contains('已满') || text.contains('名额已满') || text.contains('人数已满')) {
    return RegistrationState.full;
  }
  if (text.contains('未开放') || text.contains('尚未开始') || text.contains('未开始报名') || text.contains('报名未开始')) {
    return RegistrationState.notOpen;
  }
  if (text.contains('已截止') || text.contains('报名截止') || text.contains('报名已结束') || text.contains('已结束报名') || text.contains('结束报名')) {
    return RegistrationState.closed;
  }
  if (codes == 2) {
    // 结合报名起止时间粗判：仅在明确已超过截止时间时判已截止。
    if (registrationEnd != null && now != null && now.isAfter(registrationEnd)) {
      return RegistrationState.closed;
    }
    if (registrationStart != null && now != null && now.isBefore(registrationStart)) {
      return RegistrationState.notOpen;
    }
    return RegistrationState.available;
  }
  if (registrationEnd != null && now != null && now.isAfter(registrationEnd)) {
    return RegistrationState.closed;
  }
  if (registrationStart != null && now != null && now.isBefore(registrationStart)) {
    return RegistrationState.notOpen;
  }
  return RegistrationState.unknown;
}

/// 解析列表条目（宽松，只负责列表可见字段；详情/资格不猜测）。
SchoolActivity parseListActivity(Map<dynamic, dynamic> raw, {DateTime? now}) {
  final aid = _str(raw, ['aid', 'id']);
  final name = _cleanText(_str(raw, ['aname', 'name', 'title']));
  final posterRaw = _str(raw, ['poster', 'posterurl', 'cover']);
  final start = parseActivityTime(raw['begintime'] ?? raw['starttime']);
  final end = parseActivityTime(raw['endtime'] ?? raw['endTime']);
  final progressRaw = _str(raw, ['progress', 'registernum', 'registerinfo', 'registinfo', 'joininfo']);
  final counts = parseActivityCounts(progressRaw);
  final nowUtc = (now ?? DateTime.now()).toUtc();
  final status = inferActivityStatus(start, end, nowUtc);
  final allowed = _int(raw, ['allowednum', 'allowed']);
  return SchoolActivity(
    aid: aid,
    name: name,
    posterUrl: _posterPath(posterRaw),
    startTime: start,
    endTime: end,
    location: _cleanText(_str(raw, ['location', 'address', 'place'])),
    campus: _cleanText(_str(raw, ['campus', 'xiaoqu'])),
    category: _cleanText(_str(raw, ['typelevel2str', 'category', 'type'])),
    sponsors: _sponsorText(raw),
    abstractText: _cleanText(_str(raw, ['abstract', 'summary'])),
    partakeScore: _double(raw, ['partakescore']),
    allowedNum: allowed,
    registerCount: counts?.registered ?? _countFromProgress(progressRaw),
    remainder: counts?.remainder,
    scoreStatusName: _str(raw, ['scorestatusname']),
    status: status,
    hasDetail: false,
    source: activityOfficialOrigin,
    updatedAt: nowUtc,
  );
}

/// 海报字段可能是相对路径：统一补全为官方 HTTPS 绝对地址（仅 ruc.edu.cn 主机）。
String _posterPath(String raw) {
  if (raw.trim().isEmpty) return '';
  var s = raw.trim();
  s = s.replaceAll('\\', '/');
  if (s.startsWith('http://')) {
    s = 'https://${s.substring(7)}';
  } else if (s.startsWith('//')) {
    s = 'https:$s';
  } else if (s.startsWith('/')) {
    if (s.startsWith('/campus/')) {
      s = '$activityOfficialOrigin$s';
    } else {
      s = '$activityOfficialOrigin$s';
    }
  } else if (!s.contains('://')) {
    s = Uri.parse('$activityOfficialOrigin/').resolve(s).toString();
  }
  return sanitizeImageUrl(s) ?? '';
}

/// 列表接口解析：data.count / data.data。分页字段兼容多命名。
ActivityListPage parseActivityList(dynamic decoded, {DateTime? now}) {
  if (decoded is! Map) {
    return ActivityListPage.empty;
  }
  final map = decoded is Map<String, dynamic> ? decoded : Map<String, dynamic>.from(decoded);
  final data = map['data'];
  var count = 0;
  var rows = <dynamic>[];
  if (data is Map) {
    final c = data['count'];
    count = c is num ? c.toInt() : int.tryParse(c?.toString() ?? '') ?? 0;
    final d = data['data'];
    if (d is List) rows = d;
  } else if (data is List) {
    rows = data;
    final c = map['count'];
    count = c is num ? c.toInt() : rows.length;
  }
  final items = <SchoolActivity>[];
  final seen = <String>{};
  for (final row in rows) {
    if (row is! Map) continue;
    final item = parseListActivity(row, now: now);
    if (item.aid.isEmpty || !isValidActivityAid(item.aid)) continue;
    if (seen.add(item.aid)) items.add(item);
  }
  if (count < items.length) count = items.length;
  return ActivityListPage(count: count, items: items);
}

/// 积分文案如 “5分”/“5” -> double?
double? parseScoreValue(dynamic raw) {
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  final s = raw.toString().replaceAll('分', '').trim();
  return double.tryParse(s);
}

/// 详情接口解析：/v2/getActivity/{aid}。与列表字段同名者以详情为准。
SchoolActivity parseActivityDetail(dynamic decoded, {String? fallbackAid, DateTime? now, SchoolActivity? mergedInto}) {
  if (decoded is! Map) {
    throw const FormatException('活动详情格式异常');
  }
  final top = decoded is Map<String, dynamic> ? decoded : Map<String, dynamic>.from(decoded);
  dynamic payload = top['data'];
  if (payload is! Map) {
    if (top.containsKey('aid') || top.containsKey('aname')) {
      payload = top;
    } else {
      throw const FormatException('活动详情缺少 data');
    }
  }
  final raw = payload is Map<String, dynamic> ? payload : Map<String, dynamic>.from(payload);
  final aid = _str(raw, ['aid']).isNotEmpty ? _str(raw, ['aid']) : (fallbackAid ?? '');
  final name = _cleanText(_str(raw, ['aname', 'name', 'title']));
  final start = parseActivityTime(raw['begintime'] ?? raw['starttime']);
  final end = parseActivityTime(raw['endtime'] ?? raw['endTime']);
  final regStart = parseActivityTime(raw['registbegintime'] ?? raw['registrationstart']);
  final regEnd = parseActivityTime(raw['registendtime'] ?? raw['registrationend']);
  final progressRaw = _str(raw, raw.containsKey('progress') ? ['progress'] : ['registernum', 'registerinfo', 'registinfo']);
  final counts = parseActivityCounts(progressRaw);
  final nowUtc = (now ?? DateTime.now()).toUtc();
  final status = inferActivityStatus(start, end, nowUtc);
  final descRaw = _str(raw, ['description', 'content', 'detail']);
  final absRaw = _str(raw, ['abstract']);
  final absText = _cleanText(absRaw);
  final campus = _cleanText(_str(raw, ['campus', 'xiaoqu']));
  return SchoolActivity(
    aid: aid,
    name: name,
    posterUrl: _posterPath(_str(raw, ['posterurl', 'poster'])),
    startTime: start,
    endTime: end,
    location: _cleanText(_str(raw, ['location', 'address', 'place'])),
    campus: campus,
    category: _cleanText(_str(raw, ['typelevel2str', 'category'])),
    sponsors: _sponsorText(raw),
    abstractText: absText,
    description: sanitizeActivityHtml(descRaw),
    partakeScore: _double(raw, ['partakescore']),
    organizeScore: _double(raw, ['organizescore']),
    prizeScore: _double(raw, ['prizescore']),
    scoreStatusName: _str(raw, ['scorestatusname']),
    allowedNum: _int(raw, ['allowednum']),
    registerCount: counts?.registered,
    remainder: counts?.remainder,
    registrationStart: regStart,
    registrationEnd: regEnd,
    status: status,
    registrationState: RegistrationState.unknown,
    hasDetail: true,
    source: activityOfficialOrigin,
    updatedAt: nowUtc,
  );
}

/// POST /Regist/Info 解析：返回原始 code、msg、data 与推断状态。
RegistrationInfo parseRegistrationInfo(Map<String, dynamic> decoded, {required String aid, DateTime? now, RegistrationState? overrideState}) {
  final code = _int(decoded, ['code']);
  final msg = _cleanText(_str(decoded, ['msg', 'message']));
  final data = decoded['data'];
  final regist = decoded['regist'] ?? (data is Map ? data['regist'] : null);
  final progressCandidate = <String?>[
    _str(decoded, ['registinfo', 'registernum', 'progress', 'info']),
    msg,
    if (data is String) data,
    if (data is Map) _str(data, ['info', 'msg', 'message', 'registernum', 'progress', 'registinfo']),
  ]..removeWhere((e) => e == null || e.isEmpty);
  ({int registered, int remainder})? counts;
  for (final c in progressCandidate) {
    counts = parseActivityCounts(c);
    if (counts != null) break;
  }
  final preferState = _str(decoded, ['registrationstate', 'state']);
  RegistrationState? fromName;
  for (final s in RegistrationState.values) {
    if (s.name == preferState) fromName = s;
  }
  final state = overrideState ??
      fromName ??
      inferRegistrationState(
        code: code,
        msg: msg,
        regist: regist,
        alreadyRegistered: decoded['registered'] == true,
        now: now ?? DateTime.now(),
      );
  final dataMap = data is Map ? data : null;
  final eligibilitySource = <String, dynamic>{
    if (dataMap != null) ...Map<String, dynamic>.from(dataMap),
    ...decoded,
  };
  final eligibility = _cleanText(_str(eligibilitySource, ['eligibility', 'qualification', 'limit']));
  // 仅取与当前活动匹配的记录编号，不保留 regist 中的个人资料。
  final recordId = regist is Map && regist['aid']?.toString() == aid
      ? regist['id']?.toString()
      : null;
  return RegistrationInfo(
    registrationId: recordId != null && RegExp(r'^[1-9][0-9]*$').hasMatch(recordId)
        ? recordId
        : null,
    aid: aid,
    code: code,
    msg: msg,
    data: data,
    state: state,
    registerCount: counts?.registered,
    remainder: counts?.remainder,
    registered: state == RegistrationState.registered,
    eligibilityNote: eligibility,
    fetchedAt: (now ?? DateTime.now()).toUtc(),
  );
}

/// 积分明细解析（/Score/stats、statsByTag 或总分结构的宽松解析）。
ActivityScoreSummary parseActivityScores(dynamic decoded) {
  if (decoded is! Map) return const ActivityScoreSummary();
  final map = decoded is Map<String, dynamic> ? decoded : Map<String, dynamic>.from(decoded);
  dynamic data = map['data'];
  double? total;
  final entries = <ActivityScoreEntry>[];
  if (data is Map) {
    total = parseScoreValue(data['total'] ?? data['totalscore'] ?? data['score'] ?? data['sum'] ?? map['total']);
    final list = data['data'] ?? data['list'] ?? data['items'] ?? data['detail'] ?? data['records'];
    if (list is List) {
      for (final row in list) {
        if (row is Map) entries.add(ActivityScoreEntry.fromJson(Map<String, dynamic>.from(row)));
      }
    }
  } else if (data is List) {
    for (final row in data) {
      if (row is Map) entries.add(ActivityScoreEntry.fromJson(Map<String, dynamic>.from(row)));
    }
  }
  total ??= parseScoreValue(map['total'] ?? map['totalscore']);
  return ActivityScoreSummary(entries: entries, totalAwarded: total, loaded: true);
}

/// 我的报名列表解析（/Join/getMyJoinList，数据可能是列表或分页对象）。
List<MyActivityItem> parseMyActivityList(dynamic decoded) {
  if (decoded is! Map) return const <MyActivityItem>[];
  dynamic data = decoded['data'];
  if (data is Map) {
    data = data['data'] ?? data['list'] ?? data['items'];
  }
  if (data is! List) return const <MyActivityItem>[];
  final out = <MyActivityItem>[];
  final seen = <String>{};
  for (final row in data) {
    if (row is! Map) continue;
    final item = MyActivityItem.fromJson(Map<String, dynamic>.from(row));
    if (item.aid.isEmpty || !isValidActivityAid(item.aid)) continue;
    if (seen.add(item.aid)) out.add(item);
  }
  return out;
}
