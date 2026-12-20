import 'dart:convert';
import 'dart:typed_data';

import 'package:grademonitor/backend/service/career_lectures/career_lecture_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

/// 官网响应结构的本地替身，不加载账号、令牌或任何网络实现。
class FakeCareerClient implements CareerLectureClient {
  FakeCareerClient({required this.onPost, required this.onGet, this.onBytes});
  Future<HttpSessionResponse> Function(Uri uri, Map<String, dynamic> body)
  onPost;
  Future<HttpSessionResponse> Function(Uri uri) onGet;
  Future<Uint8List> Function(Uri uri)? onBytes;
  final List<Map<String, dynamic>> posts = <Map<String, dynamic>>[];
  final List<Uri> gets = <Uri>[];
  final List<Uri> byteRequests = <Uri>[];
  final tokens = <String?>[];
  bool closed = false;

  @override
  Future<HttpSessionResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    String? loginToken,
  }) {
    tokens.add(loginToken);
    posts.add(Map<String, dynamic>.from(body));
    return onPost(uri, body);
  }

  @override
  Future<HttpSessionResponse> getJson(Uri uri, {String? loginToken}) {
    tokens.add(loginToken);
    gets.add(uri);
    return onGet(uri);
  }

  @override
  Future<Uint8List> getBytes(Uri uri, {int maxBytes = 6 * 1024 * 1024}) {
    byteRequests.add(uri);
    return onBytes?.call(uri) ??
        Future<Uint8List>.error(const FormatException('没有海报'));
  }

  @override
  void close() => closed = true;
}

HttpSessionResponse careerResponse(
  Object? value, {
  int status = 200,
  Map<String, List<String>> headers = const {},
}) => HttpSessionResponse(
  statusCode: status,
  url: 'https://career.ruc.edu.cn/',
  headers: headers,
  bodyBytes: Uint8List.fromList(
    utf8.encode(value is String ? value : jsonEncode(value)),
  ),
);

HttpSessionResponse careerListOk(
  List<Map<String, dynamic>> rows, {
  int? total,
}) => careerResponse({
  'code': 0,
  'msg': 'success',
  'data': {'records': rows, 'total': total ?? rows.length},
});

Map<String, dynamic> careerRow(
  String id, {
  String title = '职业规划讲座',
  String coverImage = '/static/images/202611/cover.jpg',
  Object? period = 2,
  Object? type = '识途计划',
  Object? enrollStart = '2026-12-18 09:00:00',
  Object? enrollEnd = '2026-12-19 23:59:00',
  String description = '<p>职业规划正文</p>',
  String brief = '职业规划简介',
  bool includeType = true,
  bool includeEnroll = true,
}) => <String, dynamic>{
  if (id.isNotEmpty) 'id': id,
  'title': title,
  'coverImage': coverImage,
  'startTime': '2026-12-20 14:00:00',
  'endTime': '2026-12-20 16:30:00',
  'location': '学生就业创业指导中心',
  'period': period,
  'briefIntroduction': brief,
  if (includeEnroll) 'enrollStartTime': enrollStart,
  if (includeEnroll) 'enrollEndTime': enrollEnd,
  'description': description,
  if (includeType) 'type': type,
};

HttpSessionResponse careerDetailOk(Map<String, dynamic> row) =>
    careerResponse({'code': 0, 'msg': 'success', 'data': row});
