import 'dart:convert';
import 'dart:typed_data' show ByteData;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart'
    show
        FontLoader,
        KeyDownEvent,
        KeyEvent,
        LogicalKeyboardKey,
        SystemNavigator;
import 'package:material_ui/material_ui.dart';

import 'exit_app.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:xml/xml.dart';

// ─────────────────────────────────────────────────────────────
// DropRadar 설정: 아래 두 값만 본인 Supabase 프로젝트 값으로 교체
// Supabase 대시보드 → Project Settings → API
//   supabaseUrl        : Project URL (https://xxxx.supabase.co)
//   supabasePublishableKey : publishable key (sb_publishable_...)
// secret key(sb_secret_...)는 절대 앱에 넣지 마세요.
// ─────────────────────────────────────────────────────────────
const supabaseUrl = 'https://vsnxiflwjdhrkofzvejc.supabase.co';
const adminEmails = {
  'louis.develog@gmail.com',
  'toxa-dev@naver.com',
}; // 관리자 본인 계정만 관리자 메뉴 표시

bool isAdminEmail(String? email) =>
    email != null && adminEmails.contains(email);
const supabasePublishableKey = 'sb_publishable_GBqSRLqtw5Wp_6wTE1GFNQ_JZ6Uz0VX';

const rssUrl = 'https://devtoxa.github.io/drop_radar/rss.xml';

bool get supabaseConfigured =>
    !supabaseUrl.startsWith('YOUR_') &&
    !supabasePublishableKey.startsWith('YOUR_');

bool _supabaseReady = false;

/// Supabase 초기화 (한 번만). 키를 넣고 핫 리로드만 한 경우에도
/// 로그인 시점에 초기화가 보장되도록 따로 분리해 둠.
Future<void> ensureSupabase() async {
  if (!supabaseConfigured || _supabaseReady) return;
  await Supabase.initialize(
    url: supabaseUrl,
    publishableKey: supabasePublishableKey,
  );
  _supabaseReady = true;
}

/// Pretendard 웹폰트 로드 (SIL OFL 1.1, 개인·상업 무료).
/// Flutter Web 캔버스에서도 실제로 적용되도록 FontLoader로 등록한다.
/// 실패하면 기본 폰트로 동작한다.
Future<void> loadPretendard() async {
  const base = 'https://cdn.jsdelivr.net/gh/orioncactus/pretendard@v1.3.9'
      '/packages/pretendard/dist/web/static/woff2';
  final loader = FontLoader('Pretendard');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    loader.addFont(
      http
          .get(Uri.parse('$base/Pretendard-$weight.woff2'))
          .timeout(const Duration(seconds: 8))
          .then((r) => ByteData.sublistView(r.bodyBytes)),
    );
  }
  await loader.load().timeout(const Duration(seconds: 10));
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await loadPretendard();
  } catch (_) {
    // 폰트 로드 실패 시 기본 폰트로 계속한다.
  }
  await ensureSupabase();
  runApp(const DropRadarApp());
}

SupabaseClient get supabase => Supabase.instance.client;

// ─────────────────────────────────────────────────────────────
// 모델: RSS item 하나 = 이벤트 하나
// ─────────────────────────────────────────────────────────────
class PrizeEvent {
  const PrizeEvent({
    required this.id,
    required this.title,
    required this.link,
    required this.category,
    this.eventName,
    this.startDate,
    this.endDate,
    this.announceDate,
    this.prizeName,
    this.pubDate,
    this.description,
    this.searchTags = const [],
    this.status,
    this.mergedIds = const [],
  });

  final String id; // RSS guid (고정 ID, 즐겨찾기 키)
  final String title;
  final String link;
  final String category;
  final String? eventName;
  final DateTime? startDate;
  final DateTime? endDate;
  final DateTime? announceDate;
  final String? prizeName;
  final DateTime? pubDate;
  final String? description;
  final List<String> searchTags; // 사전 분석 태그 (없으면 빈 목록)
  // 상태는 status 하나로만 받는다.
  // tracking/robots_blocked/unverified/complete
  // 앱 화면의 날짜 누락 문구는 추적중/직접 확인 필요 두 값만 쓴다.
  final String? status;
  bool get robotsBlocked => status == 'robots_blocked';
  bool get isUnverified => status == 'unverified';

  /// 날짜가 없을 때 기간 줄에 넣는 문구.
  /// robots 차단과 근거 부족(unverified)은 직접 확인 필요,
  /// 그 밖의 추적 중인 항목은 추적중으로 표시한다.
  String get missingDateText =>
      (robotsBlocked || isUnverified) ? '직접 확인 필요' : '추적중';

  /// 날짜 누락 칸 안에 넣는 기호: 추적중은 ?, 직접 확인 필요는 !.
  String get missingDateSymbol => (robotsBlocked || isUnverified) ? '!' : '?';
  bool get isTrackingOrBlocked =>
      status == 'tracking' || robotsBlocked || isUnverified;

  /// 알려진 날짜가 하나라도 있는지. 캘린더에는 날짜 있는 항목만 넣는다.
  bool get hasAnyDate =>
      startDate != null || endDate != null || announceDate != null;

  /// 누락된 날짜 종류 이름 (시작/마감/발표 중 없는 것).
  List<String> get missingDateLabels => [
        if (startDate == null) '시작',
        if (endDate == null) '마감',
        if (announceDate == null) '발표',
      ];

  bool get hasMissingDate => missingDateLabels.isNotEmpty;

  final List<String> mergedIds; // 병합으로 흡수된 동일 이벤트의 다른 guid

  String get displayName =>
      (eventName != null && eventName!.isNotEmpty) ? eventName! : title;

  /// 실제로 확인된 경품명이 있는지. 빈 값과 표시용 자리표시자는 제외한다.
  bool get hasActualPrize {
    final p = prizeName?.trim();
    return p != null &&
        p.isNotEmpty &&
        p != '추적중' &&
        p != '직접 확인 필요' &&
        p != '확인 필요' &&
        p != '미정';
  }

  /// prize_events 테이블 저장용 행 (이벤트 정보는 여기 한 곳에만)
  Map<String, dynamic> toEventRow(int categoryId) => {
        'id': id,
        'title': title,
        'event_name': eventName,
        'link': link,
        'category_id': categoryId,
        'prize_name': prizeName,
        'start_date': _dateOnly(startDate),
        'end_date': _dateOnly(endDate),
        'announce_date': _dateOnly(announceDate),
      };

  static String? _dateOnly(DateTime? d) => d == null
      ? null
      : '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';

  /// prize_events 행(+조인된 카테고리 이름)에서 복원
  factory PrizeEvent.fromEventRow(Map<String, dynamic> row) {
    DateTime? parseDate(dynamic v) =>
        v == null ? null : DateTime.tryParse(v.toString());
    final cat = row['event_categories'];
    return PrizeEvent(
      id: row['id'] as String,
      title: row['title'] as String? ?? '',
      link: row['link'] as String? ?? '',
      category: (cat is Map ? cat['name'] as String? : null) ?? '기타',
      eventName: row['event_name'] as String?,
      prizeName: const {'추적중', '직접 확인 필요', '확인 필요', '미정'}.contains(
        row['prize_name'],
      )
          ? null
          : row['prize_name'] as String?,
      startDate: parseDate(row['start_date']),
      endDate: parseDate(row['end_date']),
      announceDate: parseDate(row['announce_date']),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// 동일 이벤트 그룹: 병합된 guid·같은 링크·이벤트명+상품명+마감일이
// 같은 항목은 하나의 이벤트로 묶는다. 즐겨찾기는 그룹 단위로
// 함께 켜지고 꺼지며, 목록에는 대표 하나만 보여준다.
// ─────────────────────────────────────────────────────────────
String _normEventKey(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^0-9a-z가-힣ㄱ-ㅎ]'), '');

/// 링크 비교용 정규화: www·추적 파라미터·끝 슬래시 차이는 같은 링크로 본다.
String _normLinkKey(String link) {
  final raw = link.trim();
  if (raw.isEmpty) return '';
  final uri = Uri.tryParse(raw);
  if (uri == null || uri.host.isEmpty) return raw.toLowerCase();
  var host = uri.host.toLowerCase();
  if (host.startsWith('www.')) host = host.substring(4);
  var path = uri.path;
  if (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final params = uri.queryParameters.entries
      .where(
        (e) =>
            !e.key.toLowerCase().startsWith('utm_') &&
            !{'fbclid', 'gclid', 'ref', 'source'}.contains(
              e.key.toLowerCase(),
            ),
      )
      .map((e) => '${e.key}=${e.value}')
      .toList()
    ..sort();
  return '$host$path${params.isEmpty ? '' : '?${params.join('&')}'}';
}

List<String> _sameEventKeys(PrizeEvent e) {
  final keys = <String>[];
  final linkKey = _normLinkKey(e.link);
  if (linkKey.isNotEmpty) keys.add('link:$linkKey');
  // 이벤트명+상품명+마감일이 모두 확인될 때만 같은 이벤트로 본다.
  if (e.hasActualPrize && e.endDate != null) {
    final name = _normEventKey(e.displayName);
    final prize = _normEventKey(e.prizeName!);
    if (name.isNotEmpty && prize.isNotEmpty) {
      final d = e.endDate!;
      keys.add(
        'name:$name|$prize|${d.year}-${d.month}-${d.day}',
      );
    }
  }
  return keys;
}

/// pool 안 이벤트들을 동일 이벤트 그룹으로 묶어 guid → 그룹 guid 집합 반환.
/// 병합으로 흡수된 guid(mergedIds)는 pool에 없어도 그룹에 포함된다.
Map<String, Set<String>> sameEventGroups(List<PrizeEvent> pool) {
  final parent = <String, String>{};
  String find(String id) {
    parent.putIfAbsent(id, () => id);
    var root = id;
    while (parent[root] != root) {
      root = parent[root]!;
    }
    var cur = id;
    while (parent[cur] != root) {
      final next = parent[cur]!;
      parent[cur] = root;
      cur = next;
    }
    return root;
  }

  void union(String a, String b) {
    final ra = find(a), rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  for (final e in pool) {
    find(e.id);
    for (final mergedId in e.mergedIds) {
      if (mergedId.isNotEmpty) union(e.id, mergedId);
    }
  }
  final keyOwner = <String, String>{};
  for (final e in pool) {
    for (final key in _sameEventKeys(e)) {
      final owner = keyOwner[key];
      if (owner == null) {
        keyOwner[key] = e.id;
      } else {
        union(owner, e.id);
      }
    }
  }
  final byRoot = <String, Set<String>>{};
  for (final id in parent.keys) {
    byRoot.putIfAbsent(find(id), () => {}).add(id);
  }
  return {for (final id in parent.keys) id: byRoot[find(id)]!};
}

/// 즐겨찾기 guid들을 동일 이벤트 그룹 전체로 확장한다.
/// 그룹 중 하나라도 즐겨찾기면 전부 즐겨찾기로 보이게 하기 위함.
Set<String> expandFavoriteIds(Set<String> favoriteIds, List<PrizeEvent> pool) {
  if (favoriteIds.isEmpty) return favoriteIds;
  final groups = sameEventGroups(pool);
  final expanded = {...favoriteIds};
  for (final id in favoriteIds) {
    expanded.addAll(groups[id] ?? {id});
  }
  return expanded;
}

/// 이벤트 e가 속한 동일 이벤트 그룹의 guid 전체.
Set<String> favoriteGroupIds(PrizeEvent e, List<PrizeEvent> pool) {
  final groups = sameEventGroups([...pool, e]);
  return groups[e.id] ?? {e.id};
}

/// 동일 이벤트는 대표 하나만 남긴다(앞에 있는 항목 우선).
List<PrizeEvent> dedupeSameEvents(
  List<PrizeEvent> events,
  List<PrizeEvent> pool,
) {
  final groups = sameEventGroups(pool);
  final seen = <String>{};
  return [
    for (final e in events)
      if (!(groups[e.id] ?? {e.id}).any(seen.contains))
        () {
          seen.addAll(groups[e.id] ?? {e.id});
          return e;
        }(),
  ];
}

// ─────────────────────────────────────────────────────────────
// RSS 가져오기: XML → JSON 구조(List<Map>) → PrizeEvent
// ─────────────────────────────────────────────────────────────
/// 상품명 필터 전 전체 피드 guid. 즐겨찾기 관리에서 "피드에서 사라짐"을
/// 상품명 없는 항목과 구분하기 위해 보관한다.
Set<String> allFeedIds = {};

/// 마지막으로 불러온 피드 이벤트. 즐겨찾기 토글 시 동일 이벤트
/// 그룹을 계산하는 데 쓴다.
List<PrizeEvent> lastFeedEvents = [];

Future<List<PrizeEvent>> fetchEvents() async {
  final res = await http.get(Uri.parse(rssUrl));
  if (res.statusCode != 200) {
    throw Exception('RSS를 불러오지 못했습니다 (${res.statusCode})');
  }
  final doc = XmlDocument.parse(utf8.decode(res.bodyBytes));

  String? textOf(XmlElement item, String localName) {
    for (final el in item.childElements) {
      if (el.name.local == localName) {
        final t = el.innerText.trim();
        return t.isEmpty ? null : t;
      }
    }
    return null;
  }

  // 1) XML → JSON 구조로 변환
  final jsonList = <Map<String, String?>>[
    for (final item in doc.findAllElements('item'))
      {
        'guid': textOf(item, 'guid'),
        'title': textOf(item, 'title'),
        'link': textOf(item, 'link'),
        'category': textOf(item, 'category'),
        'eventName': textOf(item, 'eventName'),
        'startDate': textOf(item, 'startDate'),
        'endDate': textOf(item, 'endDate'),
        'announceDate': textOf(item, 'announceDate'),
        'prizeName': textOf(item, 'prizeName'),
        'pubDate': textOf(item, 'pubDate'),
        'description': textOf(item, 'description'),
        'searchTags': textOf(item, 'searchTags'),
        'mergedGuids': textOf(item, 'mergedGuids'),
        'status': textOf(item, 'status'),
      },
  ];

  allFeedIds = {
    for (final j in jsonList)
      if (j['guid'] != null) j['guid']!,
  };

  // 2) JSON 구조 → 모델
  final events = jsonList
      .where((j) => j['guid'] != null && j['title'] != null)
      .map(
        (j) => PrizeEvent(
          id: j['guid']!,
          title: j['title']!,
          link: j['link'] ?? '',
          category: j['category'] ?? '기타',
          // RSS의 '추적중'은 미확인 값이라 null로 두고, 표시는
          // 추적중/직접 확인 필요 문구로 구분한다.
          eventName: j['eventName'] == '추적중' ? null : j['eventName'],
          prizeName: const {'추적중', '직접 확인 필요', '확인 필요', '미정'}.contains(
            j['prizeName'],
          )
              ? null
              : j['prizeName'],
          startDate: DateTime.tryParse(j['startDate'] ?? ''),
          endDate: DateTime.tryParse(j['endDate'] ?? ''),
          announceDate: DateTime.tryParse(j['announceDate'] ?? ''),
          pubDate: _parseRfc822(j['pubDate']),
          description: j['description'],
          status: j['status']?.trim().toLowerCase(),
          mergedIds: (j['mergedGuids'] ?? '')
              .split(RegExp(r'[,\s]+'))
              .map((t) => t.trim())
              .where((t) => t.isNotEmpty)
              .toList(),
          searchTags: (j['searchTags'] ?? '')
              .split(RegExp(r'[,|]'))
              .map((t) => t.trim())
              .where((t) => t.isNotEmpty)
              .toList(),
        ),
      )
      // 실제 경품이 확인된 이벤트를 표시하되, 추적중/직접 확인 필요
      // 항목은 상품명이 아직 없어도 레이더 마커와 Search 검색 결과에
      // 별도 상태 표시로 함께 보여준다.
      // 실제 응모 이벤트가 아니라고 판정된 항목은 피드에서 이미 숨겨져 온다.
      .where((e) => e.hasActualPrize || e.isTrackingOrBlocked)
      .toList();

  // 표시 단계 중복 제거: 같은 링크이거나, 이벤트명+상품명+마감일이
  // 같으면 하나로만 보여준다(수집기 병합을 빠져나온 중복 방어).
  String normKey(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^0-9a-z가-힣ㄱ-ㅎ]'), '');
  final seenKeys = <String>{};
  events.retainWhere((e) {
    final linkKey = e.link.trim().isEmpty ? '' : 'link:${e.link.trim()}';
    final nameKey =
        'name:${normKey(e.displayName)}|${normKey(e.prizeName ?? '')}|'
        '${e.endDate?.toIso8601String() ?? ''}';
    if ((linkKey.isNotEmpty && seenKeys.contains(linkKey)) ||
        seenKeys.contains(nameKey)) {
      return false;
    }
    if (linkKey.isNotEmpty) seenKeys.add(linkKey);
    seenKeys.add(nameKey);
    return true;
  });

  lastFeedEvents = events;

  // 마감 임박 순 (날짜 없는 건 뒤로)
  events.sort((a, b) {
    final ae = a.endDate, be = b.endDate;
    if (ae == null && be == null) return 0;
    if (ae == null) return 1;
    if (be == null) return -1;
    return ae.compareTo(be);
  });
  return events;
}

DateTime? _parseRfc822(String? s) {
  if (s == null) return null;
  // 예: Fri, 18 Dec 2026 11:27:18 +0900
  const months = {
    'Jan': 1,
    'Feb': 2,
    'Mar': 3,
    'Apr': 4,
    'May': 5,
    'Jun': 6,
    'Jul': 7,
    'Aug': 8,
    'Sep': 9,
    'Oct': 10,
    'Nov': 11,
    'Dec': 12,
  };
  final m = RegExp(r'(\d{1,2}) (\w{3}) (\d{4})').firstMatch(s);
  if (m == null) return null;
  return DateTime(
    int.parse(m.group(3)!),
    months[m.group(2)] ?? 1,
    int.parse(m.group(1)!),
  );
}

String fmtDate(DateTime? d, {bool robotsBlocked = false}) => d == null
    ? (robotsBlocked ? '직접 확인 필요' : '추적중')
    : '${d.year}.${d.month.toString().padLeft(2, '0')}.'
        '${d.day.toString().padLeft(2, '0')}';

// ─────────────────────────────────────────────────────────────
// 공통: 시작일/마감일/발표일 3색 + 사각형 점 마커
// ─────────────────────────────────────────────────────────────
const startColor = Color(0xFF03C75A); // 시작일 초록
const endColor = Color(0xFFE5484D); // 마감일 빨강
const announceColor = Color(0xFF2F6FED); // 발표일 파랑
const favoriteStarColor = Color(0xFFFFC107); // 즐겨찾기 별 노란색 (앱 전체 공통)
const headerGreen = Color(0xFFF2F2F2); // 표 헤더 연회색
const expiredColor = Color(0xFF9AA0A6); // 지난 이벤트 회색 (Search·캘린더·즐겨찾기)

/// 지난 이벤트인지: 마감일이 지났거나 피드에서 사라진 경우.
/// 레이더·Search·캘린더·즐겨찾기 모두 이 판정으로 회색 표시한다.
bool isPastDate(DateTime? d, [DateTime? today]) {
  if (d == null) return false;
  final now = DateTime.now();
  final t = today ?? DateTime(now.year, now.month, now.day);
  return DateTime(d.year, d.month, d.day).isBefore(t);
}

/// 시작·마감·발표 중 하나라도 지난 날짜가 있는지 (Search 행 회색 표시용)
bool hasPastDate(PrizeEvent e, [DateTime? today]) =>
    isPastDate(e.startDate, today) ||
    isPastDate(e.endDate, today) ||
    isPastDate(e.announceDate, today);

bool isExpiredEvent(PrizeEvent e, Set<String> feedIds, [DateTime? today]) {
  // 마감일이 남아 있으면 피드에서 사라졌어도 만료가 아니다.
  if (e.endDate != null && !isPastDate(e.endDate, today)) return false;
  if (isPastDate(e.endDate, today)) return true;
  // 마감일이 없어도 발표일이 남아 있으면 만료가 아니다.
  if (e.announceDate != null && !isPastDate(e.announceDate, today)) {
    return false;
  }
  // 알려진 날짜가 전부 지났으면 지난 이벤트다.
  final dates = [e.startDate, e.endDate, e.announceDate].whereType<DateTime>();
  if (dates.isNotEmpty && dates.every((d) => isPastDate(d, today))) {
    return true;
  }
  // 날짜로 판단할 수 없으면 피드에서 사라진 경우만 만료로 본다.
  return !feedIds.contains(e.id);
}

/// 이벤트가 이미 끝난 시점인지 (추적실패 표시 기준).
bool isEventEnded(PrizeEvent e, [DateTime? today]) {
  if (isPastDate(e.endDate, today)) return true;
  final dates = [e.startDate, e.endDate, e.announceDate].whereType<DateTime>();
  return dates.isNotEmpty && dates.every((d) => isPastDate(d, today));
}

/// 지난 이벤트 배지 (Search·캘린더 모달·즐겨찾기 공용)
class ExpiredBadge extends StatelessWidget {
  const ExpiredBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.grey.shade200,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          '만료됨',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: Colors.grey.shade600,
          ),
        ),
      );
}

/// 모바일 너비 여부. 좁은 화면에서는 범례 + 축약 표기로 바꿔
/// 글자가 잘리거나 가로로 넘치지 않게 한다.
bool isCompactWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 520;

/// 사각형 점 마커 (범례·기간·캘린더·레이더 공용)
class SquareDot extends StatelessWidget {
  const SquareDot({
    super.key,
    required this.color,
    this.size = 9,
    this.symbol,
  });

  final Color color;
  final double size;

  /// 날짜가 없을 때 칸 안에 흰색으로 넣는 ? 또는 !.
  /// 날짜가 있는 칸은 기호 없이 종류 색으로 꽉 채운다.
  final String? symbol;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        color: color,
        alignment: Alignment.center,
        child: symbol == null
            ? null
            : Text(
                symbol!,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: size * 0.72,
                  height: 1,
                  fontWeight: FontWeight.w600,
                ),
              ),
      );
}

/// 종류별 범례: 시작/마감/발표마다 날짜 있음(채움)·추적(?)·확인 필요(!)
class DateLegend extends StatelessWidget {
  const DateLegend({
    super.key,
    this.dark = false,
    this.compact = false,
    this.showFavoriteLegend = false,
  });

  /// 모바일: 시작일/마감일/발표일 대신 시작/마감/발표로 짧게
  final bool compact;

  /// 레이더 오버레이처럼 어두운 배경 위에 올릴 때 밝은 글자로 표시
  final bool dark;

  /// 캘린더에서 즐겨찾기 별 표기 설명을 함께 보여준다.
  final bool showFavoriteLegend;

  @override
  Widget build(BuildContext context) {
    TextStyle labelStyle() => TextStyle(
          fontSize: compact ? 12 : 13,
          color: dark ? const Color(0xFFD9F7E5) : null,
        );
    Widget item(Color c, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SquareDot(color: c),
            const SizedBox(width: 5),
            Text(label, style: labelStyle()),
          ],
        );
    // 종류별로 묶어 표시: 날짜 있음(채움) · 추적(?) · 확인 필요(!)
    Widget kindGroup(Color c, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SquareDot(color: c, size: 11),
            const SizedBox(width: 3),
            SquareDot(color: c, size: 13, symbol: '?'),
            const SizedBox(width: 3),
            SquareDot(color: c, size: 13, symbol: '!'),
            const SizedBox(width: 5),
            Text(label, style: labelStyle()),
          ],
        );
    return Wrap(
      spacing: compact ? 10 : 16,
      runSpacing: 4,
      children: [
        kindGroup(startColor, compact ? '시작' : '시작일'),
        kindGroup(endColor, compact ? '마감' : '마감일'),
        kindGroup(announceColor, compact ? '발표' : '발표일'),
        item(expiredColor, '지난'),
        if (showFavoriteLegend)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.star, size: 14, color: Color(0xFFFFC107)),
              const SizedBox(width: 4),
              Text('즐겨찾기', style: TextStyle(fontSize: compact ? 12 : 13)),
            ],
          ),
      ],
    );
  }
}

/// 기간 한 칸: 시작·마감·발표 세 줄. 각 줄 왼쪽 아이콘이 범례 체계다.
/// 날짜 있으면 종류 색 채움, 추적중은 흰 ?, 직접 확인 필요는 흰 !,
/// 지난 날짜는 회색 사각형.
class PeriodLines extends StatelessWidget {
  const PeriodLines({
    super.key,
    required this.event,
    this.fontSize = 13,
    this.dimmed = false,
    this.highlightLabels = const {},
  });

  final PrizeEvent event;
  final double fontSize;

  /// 캘린더에서 선택한 날짜 종류(시작/마감/발표) 줄만 강조한다.
  /// 비어 있으면(전체 선택) 어느 줄도 특별히 강조하지 않는다.
  final Set<String> highlightLabels;

  /// 지난 이벤트: 회색 + 취소선으로 표시
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    // 모바일에서도 년도까지 포함한 기존 세 줄 형식을 유지한다.
    final compact = isCompactWidth(context);
    Widget line(Color c, String label, DateTime? d) {
      final past = dimmed || isPastDate(d);
      final missing = d == null;
      final highlighted = highlightLabels.contains(label);
      // 이벤트가 끝난 뒤에도 날짜를 못 찾은 줄은 추적실패로 표시한다
      // (추적중/직접 확인 필요 모두 통일, 회색 배경 흰 기호·회색 글자).
      final failed = missing && (dimmed || isEventEnded(event));
      final missingText = failed ? '추적실패' : event.missingDateText;
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 1),
        padding: const EdgeInsets.fromLTRB(5, 2, 4, 2),
        decoration: highlighted
            ? BoxDecoration(
                color: c.withValues(alpha: 0.14),
                border: Border(left: BorderSide(color: c, width: 3)),
              )
            : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SquareDot(
              color: failed || (!missing && past) ? Colors.grey.shade400 : c,
              size: missing ? 13 : 11,
              symbol: missing ? event.missingDateSymbol : null,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                missing ? '$label: $missingText' : '$label: ${fmtDate(d)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact && fontSize > 12 ? 12 : fontSize,
                  height: 1.3,
                  fontWeight: highlighted
                      ? FontWeight.w900
                      : missing
                          ? FontWeight.w700
                          : null,
                  // 아직 안 지난 추적중/직접 확인 필요 줄은 종류 색상,
                  // 지난 날짜 줄과 추적실패 줄만 회색이다.
                  color:
                      failed || (!missing && past) ? Colors.grey.shade500 : c,
                  decoration:
                      dimmed && !missing ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        line(startColor, '시작', event.startDate),
        line(endColor, '마감', event.endDate),
        line(announceColor, '발표', event.announceDate),
      ],
    );
  }
}

/// 경품명이 있으면 경품명, 없거나 미확인('추적중'/'직접 확인 필요')이면 이벤트명
String prizeLabel(PrizeEvent e) =>
    e.hasActualPrize ? e.prizeName!.trim() : e.displayName;

/// 이벤트 목록에서 카테고리 이름들을 등장 순서대로 뽑는다.
List<String> categoriesOf(List<PrizeEvent> events) {
  final seen = <String>{};
  return [
    for (final e in events)
      if (seen.add(e.category)) e.category
  ];
}

/// Search/레이더 공용 필터: 카테고리 칩 + "즐겨찾기만" 토글
class EventFilterBar extends StatelessWidget {
  const EventFilterBar({
    super.key,
    required this.categories,
    required this.category,
    required this.favoritesOnly,
    required this.onCategory,
    required this.onFavoritesOnly,
    this.showFavorites = true,
    this.dark = false,
  });

  final List<String> categories;
  final String? category; // null = 전체
  final bool favoritesOnly;
  final void Function(String?) onCategory;
  final void Function(bool) onFavoritesOnly;

  /// "즐겨찾기만" 칩 표시 여부 (로그인 상태에서만 true)
  final bool showFavorites;

  /// 레이더 오버레이처럼 어두운 배경 위에 올릴 때의 색상
  final bool dark;

  @override
  Widget build(BuildContext context) {
    Widget chip(String label, bool selected, VoidCallback onTap,
        {IconData? icon}) {
      return selected
          ? FilledButton.icon(
              onPressed: onTap,
              style: FilledButton.styleFrom(
                backgroundColor: dark ? const Color(0xFF03C75A) : Colors.black,
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              icon:
                  icon == null ? const SizedBox.shrink() : Icon(icon, size: 15),
              label: Text(label),
            )
          : OutlinedButton.icon(
              onPressed: onTap,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                foregroundColor: dark ? const Color(0xFF7FE3A8) : null,
                side: dark ? const BorderSide(color: Color(0xFF1E7A46)) : null,
              ),
              icon:
                  icon == null ? const SizedBox.shrink() : Icon(icon, size: 15),
              label: Text(label),
            );
    }

    // 칩이 화면 가장자리에서 반쯤 잘려 보이지 않게, 가로 스크롤 대신
    // 화면 너비 안에서 줄바꿈해 모든 칩이 온전히 보이게 한다.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (showFavorites)
            chip('즐겨찾기만', favoritesOnly, () => onFavoritesOnly(!favoritesOnly),
                icon: favoritesOnly ? Icons.star : Icons.star_border),
          chip('전체', category == null, () => onCategory(null)),
          for (final c in categories)
            chip(c, category == c, () => onCategory(c),
                icon: categoryStyle(c).$1),
        ],
      ),
    );
  }
}

/// 원본 이벤트 페이지로 이동하기 전에 확인 모달을 띄운다.
/// Search 행·카드·캘린더 모달·레이더 상세·검색 결과가 모두 이 함수를 거친다.
Future<void> openEventLink(BuildContext context, PrizeEvent e) async {
  final uri = Uri.tryParse(e.link);
  if (uri == null || !uri.hasScheme) return;
  final name = e.hasActualPrize ? e.prizeName!.trim() : e.displayName;
  final go = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      // 긴 이벤트명이 작은 화면을 넘으면 스크롤로 전부 볼 수 있게 한다.
      scrollable: true,
      title: const Text('이벤트 페이지로 이동하시겠습니까?'),
      content: Text(name),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('취소'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('이동'),
        ),
      ],
    ),
  );
  if (go == true) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

int compareByEnd(PrizeEvent a, PrizeEvent b) {
  final ae = a.endDate, be = b.endDate;
  if (ae == null && be == null) return 0;
  if (ae == null) return 1;
  if (be == null) return -1;
  return ae.compareTo(be);
}

// ─────────────────────────────────────────────────────────────
// 앱
// ─────────────────────────────────────────────────────────────
class DropRadarApp extends StatelessWidget {
  const DropRadarApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DropRadar',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        fontFamily: 'Pretendard',
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F0F0F),
          brightness: Brightness.light,
        ).copyWith(
          primary: const Color(0xFF0F0F0F),
          onPrimary: Colors.white,
          secondary: const Color(0xFF2563EB),
          surface: Colors.white,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.white,
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          foregroundColor: Color(0xFF0F0F0F),
          elevation: 0,
        ),
        cardTheme: CardThemeData(
          color: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFFE5E5E5)),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF0F0F0F),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: const Color(0xFF0F0F0F),
          ),
        ),
        // 라벨 글자가 위아래로 잘리지 않게 줄 높이를 넉넉히
        chipTheme: const ChipThemeData(
          labelStyle: TextStyle(height: 1.35, fontFamily: 'Pretendard'),
          padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          selectedColor: Color(0xFFDBEAFE),
          backgroundColor: Color(0xFFF2F2F2),
          side: BorderSide.none,
          shape: StadiumBorder(),
        ),
        navigationBarTheme: NavigationBarThemeData(
          height: 80,
          backgroundColor: Colors.white,
          // 선택 탭은 연한 초록 pill + 검은 아이콘·글자로 분명히 구분하고,
          // 비선택 탭은 회색으로 대비를 키운다.
          indicatorColor: const Color(0xFFCDEEDB),
          iconTheme: WidgetStateProperty.resolveWith(
            (states) => IconThemeData(
              color: states.contains(WidgetState.selected)
                  ? const Color(0xFF0F0F0F)
                  : const Color(0xFF9E9E9E),
              size: 24,
            ),
          ),
          labelTextStyle: WidgetStateProperty.resolveWith(
            (states) => TextStyle(
              fontSize: 13,
              height: 1.35,
              fontFamily: 'Pretendard',
              color: states.contains(WidgetState.selected)
                  ? const Color(0xFF0F0F0F)
                  : const Color(0xFF9E9E9E),
              fontWeight: states.contains(WidgetState.selected)
                  ? FontWeight.w800
                  : FontWeight.w500,
            ),
          ),
        ),
        segmentedButtonTheme: const SegmentedButtonThemeData(
          style: ButtonStyle(
            textStyle: WidgetStatePropertyAll(
                TextStyle(height: 1.35, fontFamily: 'Pretendard')),
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
          ),
        ),
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0; // 0: 레이더(메인) 1: Search(검색+목록 합본) 2: 캘린더 3: 즐겨찾기
  int _resetCounter = 0;
  bool _exited = false;
  late Future<List<PrizeEvent>> _eventsFuture;
  Set<String> _favoriteIds = {};
  List<PrizeEvent> _favoriteEvents = []; // 피드에서 사라진 만료 즐겨찾기 포함
  User? _user;

  @override
  void initState() {
    super.initState();
    _eventsFuture = fetchEvents();
    if (supabaseConfigured) {
      _user = supabase.auth.currentUser;
      supabase.auth.onAuthStateChange.listen((state) {
        if (!mounted) return;
        setState(() {
          _user = state.session?.user;
          // 즐겨찾기 탭은 로그인 상태에서만 보이므로,
          // 로그아웃하면 레이더 메인으로 돌아간다.
          if (_user == null && _tab == 3) _tab = 0;
        });
        _loadFavoriteIds();
      });
      _loadFavoriteIds();
    }
  }

  Future<void> _loadFavoriteIds() async {
    if (!supabaseConfigured || _user == null) {
      setState(() {
        _favoriteIds = {};
        _favoriteEvents = [];
      });
      return;
    }
    try {
      final rows = await supabase
          .from('prize_favorites')
          .select('event_id, prize_events(*, event_categories(name))')
          .eq('user_id', _user!.id);
      if (!mounted) return;
      setState(() {
        _favoriteIds = {
          for (final r in rows as List) (r as Map)['event_id'] as String,
        };
        _favoriteEvents = [
          for (final r in rows as List)
            if ((r as Map)['prize_events'] is Map)
              PrizeEvent.fromEventRow(
                (r['prize_events'] as Map).cast<String, dynamic>(),
              ),
        ];
      });
    } catch (_) {
      // 테이블이 아직 없으면 조용히 넘어감 (README의 SQL 실행 필요)
    }
  }

  void _goHome() {
    setState(() {
      _tab = 0; // 레이더 메인으로 복귀
      _resetCounter++; // 검색·필터·페이지 상태 초기화 (뷰 재생성)
    });
  }

  Future<void> _confirmExit() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('종료하시겠습니까?'),
        content: const Text('DropRadar를 종료합니다.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('종료'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (!kIsWeb) {
      await SystemNavigator.pop();
      return;
    }
    // 웹: 스크립트로 연 창이면 닫히고, 아니면 안내 화면으로 대체
    tryCloseWindow();
    if (mounted) setState(() => _exited = true);
  }

  Future<void> _refresh() async {
    setState(() => _eventsFuture = fetchEvents());
    await _eventsFuture;
    await _loadFavoriteIds();
  }

  Future<void> _toggleFavorite(PrizeEvent e) async {
    if (!supabaseConfigured) {
      _snack('main.dart 상단에 Supabase URL과 publishable key를 먼저 넣어주세요.');
      return;
    }
    if (_user == null) {
      await _showAuthDialog();
      return;
    }
    // 동일 이벤트(병합된 guid·같은 링크·이벤트명+상품명+마감일)는
    // 그룹 전체가 함께 즐겨찾기/해제된다.
    final pool = [...lastFeedEvents, ..._favoriteEvents];
    final groupIds = favoriteGroupIds(e, pool);
    final isFav = groupIds.any(_favoriteIds.contains);
    try {
      await ensureSupabase();
      if (isFav) {
        await supabase
            .from('prize_favorites')
            .delete()
            .eq('user_id', _user!.id)
            .inFilter('event_id', groupIds.toList());
      } else {
        // 정규화 구조: 카테고리 → 이벤트 → 즐겨찾기(연결) 순서로 저장.
        // 그룹 멤버마다 이벤트 행과 즐겨찾기 연결을 함께 만든다.
        final groupEvents = <String, PrizeEvent>{e.id: e};
        for (final event in pool) {
          groupEvents.putIfAbsent(event.id, () => event);
        }
        final categoryIds = <String, int>{};
        for (final id in groupIds) {
          // 병합으로 흡수돼 피드에 없는 guid는 대표 이벤트 정보로 행을 만든다.
          final event = groupEvents[id] ?? e;
          var categoryId = categoryIds[event.category];
          if (categoryId == null) {
            final cat = await supabase
                .from('event_categories')
                .upsert({'name': event.category}, onConflict: 'name')
                .select('id')
                .single();
            categoryId = cat['id'] as int;
            categoryIds[event.category] = categoryId;
          }
          final row = event.toEventRow(categoryId)..['id'] = id;
          await supabase.from('prize_events').upsert(row, onConflict: 'id');
        }
        await supabase.from('prize_favorites').upsert(
          [
            for (final id in groupIds) {'user_id': _user!.id, 'event_id': id},
          ],
          onConflict: 'user_id,event_id',
          ignoreDuplicates: true,
        );
      }
      setState(() {
        if (isFav) {
          _favoriteIds.removeAll(groupIds);
        } else {
          _favoriteIds.addAll(groupIds);
        }
      });
      if (groupIds.length > 1) {
        _snack(
          isFav
              ? '동일한 이벤트 ${groupIds.length}개가 함께 즐겨찾기 해제됐어요'
              : '동일한 이벤트 ${groupIds.length}개가 함께 즐겨찾기 처리됐어요',
        );
      }
    } catch (err) {
      _snack('즐겨찾기 처리 실패: $err');
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _showAuthDialog({String? notice}) async {
    if (!supabaseConfigured) {
      _snack('main.dart 상단에 Supabase URL과 publishable key를 먼저 넣어주세요.');
      return;
    }
    final emailCtrl = TextEditingController();
    final pwCtrl = TextEditingController();
    var isSignUp = false;
    var busy = false;
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          // 키보드가 올라와 세로가 짧아져도 스크롤로 전부 볼 수 있게 한다.
          scrollable: true,
          title: Text(isSignUp ? '회원가입' : '로그인'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (notice != null) ...[
                Text(notice),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: '이메일'),
              ),
              TextField(
                controller: pwCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: '비밀번호'),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(error!, style: const TextStyle(color: Colors.red)),
              ],
              const SizedBox(height: 16),
              const Row(
                children: [
                  Expanded(child: Divider()),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    child: Text('또는',
                        style: TextStyle(color: Colors.grey, fontSize: 12)),
                  ),
                  Expanded(child: Divider()),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          setLocal(() {
                            busy = true;
                            error = null;
                          });
                          try {
                            await ensureSupabase();
                            // 구글 로그인 후 지금 접속한 주소로 돌아오게 함.
                            // 로컬: http://localhost:8080/
                            // 온라인: https://devtoxa.github.io/drop_radar/app/
                            // Supabase Redirect URLs에 두 주소 모두 /** 로 등록 필요.
                            await supabase.auth.signInWithOAuth(
                              OAuthProvider.google,
                              redirectTo: '${Uri.base.origin}${Uri.base.path}',
                            );
                          } on AuthException catch (e) {
                            setLocal(() => error = e.message);
                          } catch (e) {
                            setLocal(() => error = '$e');
                          } finally {
                            if (ctx.mounted) setLocal(() => busy = false);
                          }
                        },
                  icon: const Icon(Icons.login, size: 18),
                  label: const Text('Google로 로그인'),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy
                  ? null
                  : () => setLocal(() {
                        isSignUp = !isSignUp;
                        error = null;
                      }),
              child: Text(isSignUp ? '로그인으로' : '회원가입으로'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setLocal(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await ensureSupabase();
                        if (isSignUp) {
                          final res = await supabase.auth.signUp(
                            email: emailCtrl.text.trim(),
                            password: pwCtrl.text,
                            // 인증 메일 링크가 지금 접속한 주소로 돌아오게 함.
                            // 로컬: http://localhost:8080/
                            // 온라인: https://devtoxa.github.io/drop_radar/app/
                            // Supabase Redirect URLs에 두 주소 모두 /** 로 등록 필요.
                            emailRedirectTo:
                                '${Uri.base.origin}${Uri.base.path}',
                          );
                          if (res.session == null && ctx.mounted) {
                            Navigator.pop(ctx);
                            _snack('가입 완료. 이메일 인증 후 로그인해주세요.');
                            return;
                          }
                        } else {
                          await supabase.auth.signInWithPassword(
                            email: emailCtrl.text.trim(),
                            password: pwCtrl.text,
                          );
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                      } on AuthException catch (e) {
                        setLocal(() => error = e.message);
                      } catch (e) {
                        setLocal(() => error = '$e');
                      } finally {
                        if (ctx.mounted) setLocal(() => busy = false);
                      }
                    },
              child: Text(busy ? '처리 중…' : (isSignUp ? '가입하기' : '로그인')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_exited) {
      return Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.radar, size: 56, color: Color(0xFF2563EB)),
                const SizedBox(height: 16),
                const Text('종료되었습니다.',
                    style:
                        TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                const Text('브라우저 탭을 닫아 종료하세요.'),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => setState(() => _exited = false),
                  child: const Text('다시 열기'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        // 모바일에서 제목과 오른쪽 아이콘 4개가 겹치지 않게 여백을 줄인다.
        titleSpacing: isCompactWidth(context) ? 8 : null,
        title: InkWell(
          onTap: _goHome,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(7),
                      child: Image.asset(
                        'assets/icon.png',
                        width: 30,
                        height: 30,
                        fit: BoxFit.cover,
                      ),
                    ),
                    Positioned(
                      top: -6,
                      right: -14,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: const Color(0xFF2563EB),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: Colors.white, width: 1),
                        ),
                        child: const Text(
                          'BETA',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 8,
                            fontWeight: FontWeight.bold,
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 18),
                Text(
                  'DropRadar',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isCompactWidth(context) ? 17 : null,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '새로고침',
            onPressed: _refresh,
          ),
          IconButton(
            icon: const Icon(Icons.help_outline),
            tooltip: '도움말',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HelpPage()),
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.account_circle),
            tooltip: _user?.email ?? '회원정보',
            onSelected: (v) async {
              if (v == 'login') {
                await _showAuthDialog();
              } else if (v == 'favorites') {
                if (_user == null) {
                  await _showAuthDialog();
                } else {
                  setState(() => _tab = 3);
                }
              } else if (v == 'admin') {
                await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AdminPage()),
                );
              } else if (v == 'logout') {
                await supabase.auth.signOut();
              }
            },
            itemBuilder: (_) => [
              if (_user != null)
                PopupMenuItem(
                  enabled: false,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text(
                      _user!.email ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              if (_user != null)
                const PopupMenuItem(
                  value: 'favorites',
                  child: Row(
                    children: [
                      Icon(Icons.star, size: 18, color: favoriteStarColor),
                      SizedBox(width: 8),
                      Text('즐겨찾기 관리'),
                    ],
                  ),
                ),
              if (isAdminEmail(_user?.email))
                const PopupMenuItem(
                  value: 'admin',
                  child: Row(
                    children: [
                      Icon(Icons.admin_panel_settings, size: 18),
                      SizedBox(width: 8),
                      Text('관리자'),
                    ],
                  ),
                ),
              if (_user == null)
                const PopupMenuItem(
                  value: 'login',
                  child: Row(
                    children: [
                      Icon(Icons.login, size: 18),
                      SizedBox(width: 8),
                      Text('로그인'),
                    ],
                  ),
                )
              else
                const PopupMenuItem(value: 'logout', child: Text('로그아웃')),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.power_settings_new),
            tooltip: '종료',
            onPressed: _confirmExit,
          ),
        ],
      ),
      body: FutureBuilder<List<PrizeEvent>>(
        future: _eventsFuture,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('불러오기 실패\n${snap.error}', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(
                        onPressed: _refresh, child: const Text('다시 시도')),
                  ],
                ),
              ),
            );
          }
          final events = snap.data ?? [];
          final feedIds = events.map((e) => e.id).toSet();
          // Search 즐겨찾기 필터에서 만료된 즐겨찾기도 보이게 병합
          // (피드에 있는 이벤트는 피드 쪽 정보를 우선)
          // 동일 이벤트는 대표 하나만, 즐겨찾기는 그룹 전체로 확장해
          // 어느 guid로 즐겨찾기했든 같은 이벤트 전체가 별로 보이게 한다.
          final searchEvents = dedupeSameEvents(
            [
              ...events,
              for (final e in _favoriteEvents)
                if (!feedIds.contains(e.id)) e,
            ],
            [...events, ..._favoriteEvents],
          );
          final expandedFavoriteIds = expandFavoriteIds(_favoriteIds, [
            ...events,
            ..._favoriteEvents,
          ]);
          return IndexedStack(
            index: _tab,
            children: [
              RadarView(
                key: ValueKey('radar-$_resetCounter'),
                events: searchEvents,
                favoriteIds: expandedFavoriteIds,
                isLoggedIn: _user != null,
                onToggleFavorite: _toggleFavorite,
                onLogin: _showAuthDialog,
                active: _tab == 0,
              ),
              SearchView(
                key: ValueKey('search-$_resetCounter'),
                events: searchEvents,
                feedIds: feedIds,
                favoriteIds: expandedFavoriteIds,
                isLoggedIn: _user != null,
                onToggleFavorite: _toggleFavorite,
                onRefresh: _refresh,
                onLogin: _showAuthDialog,
              ),
              CalendarView(
                key: ValueKey('cal-$_resetCounter'),
                // 피드에서 사라진 즐겨찾기도 회색으로 보이게 병합본 전달
                events: searchEvents,
                feedIds: feedIds,
                favoriteIds: expandedFavoriteIds,
                isLoggedIn: _user != null,
                onToggleFavorite: _toggleFavorite,
                onLogin: _showAuthDialog,
              ),
              FavoritesView(
                key: ValueKey('fav-$_resetCounter'),
                events: searchEvents,
                feedIds: allFeedIds,
                favoriteIds: expandedFavoriteIds,
                isLoggedIn: _user != null,
                onToggleFavorite: _toggleFavorite,
                onRefresh: _refresh,
                onLogin: _showAuthDialog,
              ),
            ],
          );
        },
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _user == null && _tab == 3 ? 0 : _tab,
        onDestinationSelected: (i) {
          // 비로그인에서 즐겨찾기 탭을 누르면 로그인 안내를 띄운다.
          if (i == 3 && _user == null) {
            _showAuthDialog(
              notice: '즐겨찾기는 로그인이 필요합니다. '
                  '로그인하면 즐겨찾기 탭과 필터를 사용할 수 있어요.',
            );
            return;
          }
          setState(() => _tab = i);
        },
        destinations: [
          const NavigationDestination(icon: Icon(Icons.radar), label: '레이더'),
          const NavigationDestination(
              icon: Icon(Icons.search), label: 'Search'),
          const NavigationDestination(
              icon: Icon(Icons.calendar_month), label: '캘린더'),
          // 즐겨찾기 탭은 비로그인에서 희미하게, 로그인하면 선명하게.
          NavigationDestination(
            icon: Icon(
              Icons.star,
              color: _user == null ? Colors.grey.withValues(alpha: 0.4) : null,
            ),
            selectedIcon: Icon(
              Icons.star,
              color: _user == null
                  ? Colors.grey.withValues(alpha: 0.4)
                  : favoriteStarColor,
            ),
            label: '즐겨찾기',
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// 의미분석 검색 (앱 안에서 동작, 외부 API 없음)
// 동의어 확장 + 띄어쓰기 무시 + 토큰/부분일치/유사도 점수
// ─────────────────────────────────────────────────────────────
class SearchResult {
  const SearchResult(this.event, this.score, {this.exact = false});
  final PrizeEvent event;
  final double score;

  /// 검색어가 경품명·이벤트명·카테고리·검색 태그에 직접 들어 있는 경우.
  /// false면 동의어·초성·유사도로 걸린 비슷한 결과다.
  final bool exact;
}

const _synonymGroups = <List<String>>[
  ['폰', '스마트폰', '휴대폰', '핸드폰', '아이폰', '갤럭시', '모바일'],
  [
    '상품권',
    '기프트카드',
    '쿠폰',
    '포인트',
    '페이',
    '네이버페이',
    '온누리',
    '모바일상품권',
    '문화상품권',
    '백화점상품권'
  ],
  [
    '치킨',
    '음식',
    '식품',
    '먹거리',
    '배달',
    '피자',
    '햄버거',
    '버거',
    'bhc',
    '교촌',
    '굽네',
    'bbq',
    '맘스터치',
    '맥도날드',
    '롯데리아'
  ],
  [
    '커피',
    '카페',
    '스타벅스',
    '아메리카노',
    '음료',
    '투썸',
    '메가커피',
    '컴포즈',
    '이디야',
    '할리스',
    '베이커리',
    '디저트',
    '케이크'
  ],
  ['노트북', '랩탑', '맥북', '컴퓨터', 'pc', '데스크탑', '그램'],
  ['태블릿', '아이패드', '갤럭시탭', '패드'],
  ['이어폰', '에어팟', '버즈', '헤드폰', '헤드셋', '오디오', '스피커'],
  ['시계', '워치', '스마트워치', '애플워치', '갤럭시워치'],
  ['tv', '티비', '텔레비전', '모니터', '디스플레이'],
  ['숙박', '호텔', '리조트', '펜션', '여행', '항공', '비행기', '항공권'],
  ['화장품', '뷰티', '스킨케어', '메이크업', '향수', '립스틱'],
  ['옷', '패션', '의류', '신발', '운동화', '가방', '백팩'],
  ['게임', '플스', '플레이스테이션', '닌텐도', '스위치', '콘솔', 'ps5'],
  ['자동차', '차량', '전기차', 'suv'],
  ['냉장고', '세탁기', '에어컨', '청소기', '가전', '로봇청소기', '건조기'],
  ['영화', '티켓', '공연', '콘서트', '뮤지컬', '문화', 'cgv', '롯데시네마'],
  ['돈', '현금', '상금', '지원금', '페이백', '캐시백', '환급'],
  // 브랜드 ↔ 제품
  ['애플', '아이폰', '아이패드', '에어팟', '맥북', '애플워치'],
  ['삼성', '갤럭시', '갤럭시탭', '버즈', '갤럭시워치'],
  ['네이버', '네이버페이'],
  ['편의점', 'cu', 'gs25', '세븐일레븐', '이마트24'],
  // PC 부품
  [
    '키보드',
    '마우스',
    '그래픽카드',
    'ssd',
    '메모리',
    '메인보드',
    '쿨러',
    '케이스',
    '파워',
    '모니터암',
    '컴퓨터부품'
  ],
];

/// 동의어는 아니지만 함께 찾는 연관어 (검색 결과 확장용).
const _relatedTerms = <String, List<String>>{
  '아이패드': ['태블릿', '에어팟', '애플', '노트북', '스마트폰', '애플워치'],
  '태블릿': ['아이패드', '갤럭시탭', '에어팟', '노트북', '스마트폰'],
  '에어팟': ['이어폰', '아이패드', '아이폰', '애플', '버즈'],
  '이어폰': ['에어팟', '버즈', '헤드폰', '스마트폰'],
  '스마트폰': ['아이폰', '갤럭시', '에어팟', '스마트워치', '태블릿'],
  '아이폰': ['스마트폰', '에어팟', '애플워치', '아이패드', '애플'],
  '갤럭시': ['스마트폰', '버즈', '갤럭시탭', '갤럭시워치', '삼성'],
  '노트북': ['맥북', '태블릿', '모니터', '키보드', '마우스', '컴퓨터'],
  '컴퓨터': ['노트북', '모니터', '키보드', '마우스', '그래픽카드', 'ssd'],
  '모니터': ['노트북', '컴퓨터', '키보드', '마우스', 'tv'],
  '치킨': ['음식', '상품권', '피자', '햄버거', '커피', '배달', '맘스터치'],
  '음식': ['치킨', '피자', '햄버거', '커피', '상품권', '배달'],
  '햄버거': ['맘스터치', '치킨', '음식', '상품권', '커피'],
  '커피': ['스타벅스', '카페', '상품권', '치킨', '디저트'],
  '상품권': ['네이버페이', '포인트', '쿠폰', '기프트카드', '편의점', '커피', '치킨'],
  '포인트': ['네이버페이', '상품권', '쿠폰', '현금'],
  '쿠폰': ['상품권', '포인트', '커피', '치킨'],
  '네이버페이': ['포인트', '상품권', '쿠폰', '네이버'],
  '편의점': ['cu', 'gs25', '상품권', '커피', '음식'],
  '숙박': ['호텔', '여행', '항공권', '리조트'],
  '여행': ['숙박', '항공권', '호텔', '상품권'],
  '게임': ['플레이스테이션', '닌텐도', '스위치', '컴퓨터', '그래픽카드'],
  '가전': ['냉장고', '세탁기', '에어컨', '청소기', 'tv'],
  '화장품': ['뷰티', '향수', '스킨케어', '상품권'],
  '패션': ['옷', '신발', '운동화', '가방', '상품권'],
  '영화': ['티켓', '공연', '콘서트', '문화'],
  '현금': ['상금', '포인트', '상품권', '페이백'],
  '자동차': ['전기차', 'suv', '상품권'],
};

const _stopWords = {
  '경품',
  '이벤트',
  '응모',
  '당첨',
  '추첨',
  '증정',
  '무료',
  '행사',
  '참여',
  '신청',
  '있는',
  '하는',
  '에서',
  '으로',
  '주세요',
  '찾아',
  '보여',
  '알려',
};

String _norm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^0-9a-z가-힣ㄱ-ㅎ]'), '');

List<String> _tokens(String s) => s
    .toLowerCase()
    .split(RegExp(r'[^0-9a-z가-힣ㄱ-ㅎ]+'))
    .where((t) => t.isNotEmpty)
    .toList();

bool _termMatches(String token, String word) {
  if (token == word) return true;
  // 1글자 단어('차', '돈')가 부분일치로 엉뚱하게 확장되지 않게 한다.
  if (token.length < 2 || word.length < 2) return false;
  return token.contains(word) || word.contains(token);
}

Set<String> _expand(String token) {
  final out = {token};
  // 첫 번째로 맞는 그룹만 확장한다. 아이패드가 태블릿 그룹과 애플 브랜드
  // 그룹에 모두 있어 에어팟·맥북 같은 무관한 결과까지 섞이는 것을 막는다.
  for (final group in _synonymGroups) {
    if (group.any((w) => _termMatches(token, w))) {
      out.addAll(group);
      break;
    }
  }
  return out;
}

/// 한글 초성 추출 (ㅇㅇㅍㄷ → 아이패드 검색용)
String _choseong(String s) {
  const initials = [
    'ㄱ',
    'ㄲ',
    'ㄴ',
    'ㄷ',
    'ㄸ',
    'ㄹ',
    'ㅁ',
    'ㅂ',
    'ㅃ',
    'ㅅ',
    'ㅆ',
    'ㅇ',
    'ㅈ',
    'ㅉ',
    'ㅊ',
    'ㅋ',
    'ㅌ',
    'ㅍ',
    'ㅎ',
  ];
  final buf = StringBuffer();
  for (final rune in s.runes) {
    if (rune >= 0xAC00 && rune <= 0xD7A3) {
      buf.write(initials[(rune - 0xAC00) ~/ 588]);
    } else {
      buf.writeCharCode(rune);
    }
  }
  return buf.toString();
}

bool _isChoseongQuery(String q) =>
    q.isNotEmpty && q.runes.every((r) => r >= 0x3131 && r <= 0x314E);

/// 사전에 있는 개념어 중 이 이벤트 본문에 실제로 등장하는 것들.
/// 태그가 없어도 상품명·이벤트명·설명에서 개념을 뽑아 추천에 쓴다.
Set<String> _eventConcepts(PrizeEvent e) {
  final text = _norm(
      '${e.prizeName ?? ''} ${e.displayName} ${e.category} ${e.description ?? ''} ${e.searchTags.join(' ')}');
  final out = <String>{};
  for (final group in _synonymGroups) {
    for (final w in group) {
      if (w.length >= 2 && text.contains(_norm(w))) out.add(w);
    }
  }
  for (final w in _relatedTerms.keys) {
    if (w.length >= 2 && text.contains(_norm(w))) out.add(w);
  }
  // 카테고리 개념은 넣지 않는다: PC/IT 전체가 태블릿 검색에 걸리는 오탐 방지
  return out;
}

/// 글자 2-gram 유사도 (띄어쓰기/오타에 강하게)
double _similarity(String a, String b) {
  if (a.isEmpty || b.isEmpty) return 0;
  if (a == b) return 1;
  Set<String> grams(String s) => {
        for (var i = 0; i + 1 < s.length; i++) s.substring(i, i + 2),
      };
  final ga = grams(a), gb = grams(b);
  if (ga.isEmpty || gb.isEmpty) return 0;
  final inter = ga.intersection(gb).length;
  return 2 * inter / (ga.length + gb.length);
}

double _fieldScore(String? field, Set<String> terms, double weight) {
  if (field == null || field.isEmpty) return 0;
  final normField = _norm(field);
  final fieldTokens = _tokens(field).map(_norm).toSet();
  var best = 0.0;
  for (final term in terms) {
    final t = _norm(term);
    if (t.isEmpty) continue;
    double s;
    if (fieldTokens.contains(t)) {
      s = 1.0;
    } else if (normField.contains(t)) {
      s = 0.8;
    } else {
      s = _similarity(t, normField) * 0.7;
      for (final ft in fieldTokens) {
        s = math.max(s, _similarity(t, ft) * 0.75);
      }
      if (s < 0.75) s = 0; // 유사도만으로는 약하게, 키워드 직접 일치 우선
    }
    // 원래 검색어(첫 항목) 일치를 동의어 일치보다 높게
    if (term != terms.first) s *= 0.65;
    best = math.max(best, s);
  }
  return best * weight;
}

/// 의미분석 검색: 관련도 순 결과 (점수 0 제외)
List<SearchResult> semanticSearch(List<PrizeEvent> events, String query) {
  final rawTokens =
      _tokens(query).where((t) => !_stopWords.contains(t)).toList();
  final tokens = rawTokens.isEmpty ? _tokens(query) : rawTokens;
  if (tokens.isEmpty) return const [];
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final wantsSoon = query.contains('마감') ||
      query.contains('임박') ||
      query.contains('오늘') ||
      query.contains('이번주') ||
      query.contains('이번 주');

  final results = <SearchResult>[];
  for (final e in events) {
    var score = 0.0;
    var matchedTokens = 0;
    var exact = false;
    final concepts = _eventConcepts(e);
    for (final token in tokens) {
      // 키워드 중심: 검색어 직접 일치를 가장 강하게, 동의어 확장은
      // 직접 일치가 없을 때만 약하게 반영한다. 의미분석/연관어 때문에
      // 키워드와 무관한 결과가 섞이는 것을 막기 위해서다.
      double directScore(Set<String> terms) =>
          _fieldScore(e.prizeName, terms, 20) +
          _fieldScore(e.displayName, terms, 14) +
          (e.searchTags.isEmpty
              ? 0.0
              : _fieldScore(e.searchTags.join(' '), terms, 10)) +
          _fieldScore(e.category, terms, 6) +
          _fieldScore(e.description, terms, 3);
      // 정확 일치: 검색어가 경품명·이벤트명·카테고리·검색 태그에
      // 그대로 들어 있는 경우만 센다(유사도·동의어는 비슷한 결과).
      final nt = _norm(token);
      if (nt.isNotEmpty &&
          [
            e.prizeName,
            e.displayName,
            e.category,
            e.searchTags.join(' '),
          ].any((f) => f != null && _norm(f).contains(nt))) {
        exact = true;
      }
      var s = directScore({token});
      if (s <= 0) {
        final expanded = _expand(token)..remove(token);
        if (expanded.isNotEmpty) s = directScore(expanded) * 0.3;
      }
      if (concepts.any((c) => _termMatches(token, c))) {
        s += 2;
      }
      // 연관어(아이패드→에어팟 등)는 추천 박스에만 쓰고 검색 결과에는
      // 넣지 않는다. 무관한 이벤트가 결과에 섞이는 것을 막기 위해서다.
      // 초성 검색 (ㅇㅇㅍㄷ → 아이패드)
      if (_isChoseongQuery(token) &&
          _choseong(_norm('${e.prizeName ?? ''} ${e.displayName}'))
              .contains(token)) {
        s += 8;
      }
      if (s > 0) matchedTokens++;
      score += s;
    }
    if (score <= 0) continue;
    // 여러 단어를 모두 포함하면 가산
    if (tokens.length > 1 && matchedTokens == tokens.length) score *= 1.3;
    // 마감 임박 의도면 가까운 마감 가산, 지난 마감 감산
    if (e.endDate != null) {
      final diff = e.endDate!.difference(today).inDays;
      if (diff < 0) {
        score *= 0.5;
      } else if (wantsSoon && diff <= 7) {
        score += 5;
      } else if (diff <= 3) {
        score += 1;
      }
    }
    results.add(SearchResult(e, score, exact: exact));
  }
  results.sort((a, b) {
    final c = b.score.compareTo(a.score);
    return c != 0 ? c : compareByEnd(a.event, b.event);
  });
  return results;
}

// ─────────────────────────────────────────────────────────────
// 검색창: 타이핑 중에는 목록을 바꾸지 않고, 엔터나 옆 검색 버튼을
// 눌렀을 때만 검색한다. 추천어 박스는 띄우지 않는다.
// ─────────────────────────────────────────────────────────────
class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    required this.controller,
    required this.hintText,
    required this.onSubmitted,
    this.onCleared,
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onSubmitted;
  final VoidCallback? onCleared;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) => TextField(
          controller: controller,
          textInputAction: TextInputAction.search,
          style: const TextStyle(fontSize: 17),
          decoration: InputDecoration(
            hintText: hintText,
            prefixIcon: const Icon(Icons.search, size: 24),
            suffixIcon: value.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: '지우기',
                    onPressed: () {
                      controller.clear();
                      onCleared?.call();
                    },
                  ),
            border: InputBorder.none,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 8, vertical: 18),
          ),
          onSubmitted: (v) => onSubmitted(v.trim()),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// 도움말 페이지
// ─────────────────────────────────────────────────────────────

/// 관리자 페이지: 본인 계정(adminEmails)으로 로그인했을 때만 메뉴에 보인다.
/// 봇 on/off는 Supabase bot_settings에 저장되고, 수집 봇(crawler.py)이
/// 실행 시작 때 읽어 반영한다. 쓰기는 RLS로 관리자 이메일만 허용된다.
class AdminPage extends StatefulWidget {
  const AdminPage({super.key});
  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  static const _sources = {
    'google_news': '구글 뉴스',
    'bing_news': '빙 뉴스',
    'ppomppu': '뽐뿌 이벤트게시판',
    'danawa': '다나와',
    'compuzone': '컴퓨존',
    'quasarzone': '퀘이사존',
  };
  /// robots 정책/403으로 차단이 확인된 소스: 토글 불가.
  static const _blockedSources = {
    'quasarzone': '403 차단 확인됨',
  };
  final Map<String, bool> _values = {
    'bot_enabled': true,
    'source_google_news_enabled': true,
    'source_bing_news_enabled': true,
    'source_ppomppu_enabled': true,
    'source_danawa_enabled': true,
    'source_compuzone_enabled': false,
    'source_quasarzone_enabled': false,
  };
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await supabase.from('bot_settings').select('key,value');
      for (final r in rows) {
        final k = r['key'] as String?;
        if (k != null && _values.containsKey(k)) {
          _values[k] = r['value'] == true;
        }
      }
    } catch (e) {
      _error = 'bot_settings 테이블을 읽지 못했습니다. flutter/supabase.sql을 '
          'Supabase SQL Editor에서 실행했는지 확인하세요.\n$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 토글 가능한 소스 키 (차단 확인된 소스 제외).
  List<String> get _sourceKeys => [
        for (final name in _sources.keys)
          if (!_blockedSources.containsKey(name)) 'source_${name}_enabled',
      ];

  int get _enabledSourceCount =>
      _sourceKeys.where((k) => _values[k] == true).length;

  /// 전체 토글 표시: 전부 켜짐 true / 전부 꺼짐 false / 일부만 켜짐 null.
  bool? get _allValue {
    final count = _enabledSourceCount;
    if (count == _sourceKeys.length) return true;
    if (count == 0) return false;
    return null;
  }

  Future<void> _save(Map<String, bool> changes) async {
    final previous = {for (final k in changes.keys) k: _values[k]!};
    setState(() => _values.addAll(changes));
    try {
      await supabase.from('bot_settings').upsert(
        [
          for (final e in changes.entries) {'key': e.key, 'value': e.value},
        ],
        onConflict: 'key',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('저장됐어요. 다음 수집 실행부터 반영됩니다.')));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _values.addAll(previous));
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('저장 실패: $e')));
      }
    }
  }

  /// 전체 토글: 소스별 토글까지 모두 켜거나 모두 끈다.
  Future<void> _toggleAll(bool value) => _save({
        'bot_enabled': value,
        for (final k in _sourceKeys) k: value,
      });

  /// 소스 개별 토글: 전부 켜지면 봇 전체도 켜고, 전부 꺼지면 봇
  /// 전체도 끈다. 일부만 켜진 상태에서는 봇 전체 설정을 그대로 둔다.
  Future<void> _toggleSource(String key, bool value) {
    final states = [
      for (final k in _sourceKeys) k == key ? value : _values[k] == true,
    ];
    if (states.every((v) => v)) return _save({'bot_enabled': true, key: value});
    if (states.every((v) => !v)) {
      return _save({'bot_enabled': false, key: value});
    }
    return _save({key: value});
  }

  @override
  Widget build(BuildContext context) {
    final user = supabase.auth.currentUser;
    if (!isAdminEmail(user?.email)) {
      return Scaffold(
        appBar: AppBar(title: const Text('관리자')),
        body: const Center(child: Text('관리자만 접근할 수 있습니다.')),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('관리자')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Card(
                    color: const Color(0xFFFFF8E1),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_error!),
                    ),
                  ),
                SwitchListTile(
                  title: const Text('수집 봇 전체'),
                  subtitle: Text(switch (_allValue) {
                    true => '소스 전부 켜짐 · 누르면 전부 꺼집니다',
                    false => '소스 전부 꺼짐 · 수집 실행이 건너뛰어집니다',
                    null =>
                      '소스 일부만 켜짐 ($_enabledSourceCount/${_sourceKeys.length}) · 봇 전체는 ${_values['bot_enabled']! ? '켜짐' : '꺼짐'} · 누르면 전부 켜집니다',
                  }),
                  // material_ui SwitchListTile은 tristate가 없어
                  // 일부만 켜짐은 부제목으로 구분하고 스위치는 켜짐으로 둔다.
                  value: _allValue != false,
                  // 전부 켜진 상태면 전부 끄고, 그 외에는 전부 켠다.
                  onChanged: (_) => _toggleAll(_allValue != true),
                ),
                const Divider(),
                for (final e in _sources.entries)
                  SwitchListTile(
                    title: Row(
                      children: [
                        Text(e.value),
                        if (_blockedSources.containsKey(e.key)) ...[
                          const SizedBox(width: 8),
                          Chip(
                            label: const Text('차단됨'),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ],
                    ),
                    subtitle: Text(_blockedSources.containsKey(e.key)
                        ? '${e.key} · ${_blockedSources[e.key]} · 토글 불가'
                        : e.key),
                    value: _blockedSources.containsKey(e.key)
                        ? false
                        : _values['source_${e.key}_enabled']!,
                    // 차단 확인된 소스는 전체 토글로도 켜지지 않는다.
                    // 저장된 설정값 자체는 건드리지 않는다.
                    onChanged: _blockedSources.containsKey(e.key)
                        ? null
                        : (v) =>
                            _toggleSource('source_${e.key}_enabled', v),
                  ),
                const Divider(),
                const ListTile(
                  title: Text('수집 상태'),
                  subtitle: Text('수집은 하루 1회 새벽 실행 예정이며, '
                      '설정 변경은 다음 실행부터 반영됩니다. '
                      '실행 기록은 GitHub Actions에서 확인할 수 있습니다.'),
                ),
              ],
            ),
    );
  }
}

class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  Widget _section(String title, IconData icon, List<String> lines) {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(icon, color: const Color(0xFF0F0F0F), size: 20),
              const SizedBox(width: 8),
              Text(title,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.bold)),
            ]),
            const SizedBox(height: 12),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(line, style: const TextStyle(height: 1.45)),
              ),
          ],
        ),
      ),
    );
  }

  /// 날짜 색상 규칙: 네모 기호 자체에 시작 초록/마감 빨강/발표 파랑 적용
  Widget _dateColorSection() {
    Widget rule(Color c, String label) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              SquareDot(color: c, size: 11),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(height: 1.45, color: c)),
            ],
          ),
        );
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(children: [
              Icon(Icons.palette, color: Color(0xFF03C75A), size: 20),
              SizedBox(width: 8),
              Text('날짜 색상 규칙',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ]),
            const SizedBox(height: 12),
            rule(startColor, '초록: 시작일'),
            rule(endColor, '빨강: 마감일'),
            rule(announceColor, '파랑: 발표일'),
            rule(expiredColor, '회색: 지난 날짜'),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: DateLegend(showFavoriteLegend: true),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                  '범례는 앱 전체에서 같은 체계입니다. 시작(초록)·마감(빨강)·발표(파랑)마다 날짜 있음(꽉 찬 사각형)·추적(종류 색 배경 흰 ?)·확인 필요(종류 색 배경 흰 !)를 묶어 표시하고, 지난 날짜는 회색 사각형·회색 글자입니다. 캘린더 즐겨찾기 별은 지난 날짜여도 노란색 마크이며, 레이더 중심 쪽 사각형 테두리는 오늘 영역입니다.',
                  style: TextStyle(height: 1.45)),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                  '기간은 시작·마감·발표 세 줄로 표시하고, 각 줄 왼쪽 아이콘이 범례 체계입니다. 날짜가 있으면 종류 색으로 꽉 채우고, 추적중이면 종류 색 배경에 흰색 ?, 직접 확인 필요면 흰색 !를 넣으며, 지난 날짜는 회색 사각형입니다. 날짜가 하나도 없는 이벤트는 레이더에 [?] 또는 [!] 사각 마커로 표시됩니다.',
                  style: TextStyle(height: 1.45)),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                  'Search·캘린더·즐겨찾기 공통 규칙입니다. 마감일이 지난 이벤트만 만료로 표시합니다. 마감일이나 발표일이 남아 있으면 피드에서 사라졌어도 만료가 아닙니다. 만료된 이벤트는 회색으로 표시되고, 목록에서는 아래쪽에 취소선과 "만료됨" 배지가 붙습니다. 레이더에는 지난 이벤트를 표시하지 않습니다. '
                  '이벤트가 끝난 뒤에도 날짜를 못 찾은 줄은 추적중/직접 확인 필요가 아니라 "추적실패"로 회색 표시합니다(회색 칸에 흰 ?/! 유지). 아직 안 지난 추적중/직접 확인 필요 줄은 종류 색상을 유지합니다.',
                  style: TextStyle(height: 1.45)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('도움말')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
        children: [
          _section('DropRadar 소개', Icons.radar, const [
            '경품 응모 이벤트 소식을 모아 보여주는 앱입니다.',
            '이벤트 정보는 RSS 피드로 수집됩니다. 이미 있는 이벤트가 다시 수집되면 새 항목을 쌓지 않고 기존 항목이 수정되는 업데이트 방식이며, 앱을 열 때마다 최신 피드를 가져와 표시합니다.',
            '앱을 열면 레이더가 메인으로 먼저 나옵니다. 하단 탭은 레이더·Search·캘린더·즐겨찾기이고, 즐겨찾기 탭은 로그인 전에는 희미하게 표시되며 누르면 로그인 안내가 뜹니다. Search는 상단 검색 영역 아래에 이벤트 목록이 바로 이어지는 한 화면입니다. 상단 DropRadar 로고를 누르면 레이더 메인으로 돌아가 검색·필터가 초기화됩니다. 오른쪽 위 전원 버튼으로 종료할 수 있습니다.',
          ]),
          _section('Search 사용법', Icons.search, const [
            '상단에서 검색하고, 바로 아래 표에서 경품명/이벤트명과 기간을 한눈에 봅니다. 검색 전에는 마감 임박 순 전체 목록, 검색하면 같은 화면에서 관련도 순 결과로 바뀝니다. 검색어를 입력한 뒤 엔터를 치거나 검색창 옆 검색 버튼을 누르면 검색됩니다.',
            '타이핑하는 동안에는 목록이 바뀌지 않습니다. 엔터를 치거나 검색 버튼을 누르면 그때 검색 결과로 넘어갑니다. 검색은 먼저 키워드가 경품명·이벤트명 등에 정확히 일치하는 항목을 찾습니다. 정확히 일치하는 결과가 없으면 검색 태그·동의어·초성·글자 유사도로 비슷한 항목을 찾아 "비슷한 검색 결과"라고 표시해 보여줍니다. 단, 카테고리나 즐겨찾기 필터가 걸린 상태에서는 비슷한 결과를 띄우지 않습니다. 초성(ㅇㅇㅍㄷ)으로 검색해도 아이패드 같은 단어가 걸립니다. "폰"으로 검색하면 스마트폰 경품도, "상품권"으로 검색하면 쿠폰·기프트카드도 함께 나옵니다. 카테고리 칩으로 더 좁힐 수 있고, 로그인하면 "즐겨찾기만" 토글도 나타납니다. "검색 지우기"를 누르면 전체 목록으로 돌아갑니다.',
            '검색어와 카테고리 필터는 함께 적용됩니다. 카테고리를 고른 상태에서 검색 결과가 0건이면 추천 상품 목록은 뜨지 않고 0건으로만 표시됩니다. 카테고리가 "전체"일 때 검색 결과가 0건이면 다른 경품을 추천으로 보여줍니다.',
            '아래 페이지 번호로 넘기며 봅니다(페이지당 8개). 행을 누르면 이동 확인 후 원본 이벤트 페이지가 열립니다. 기간은 모바일에서도 시작·마감·발표 세 줄로 년도까지 표시됩니다(예: 시작: 2026.12.21). 날짜가 없는 줄은 색상 칸 안의 흰색 ?/!와 함께 추적중 또는 직접 확인 필요로 표시됩니다.',
          ]),
          _section('캘린더 사용법', Icons.calendar_month, const [
            '상단 탭에서 오늘/주간/월간/연간으로 나눠 볼 수 있습니다. 모든 보기는 잔디 형태로, 칸 색이 진할수록 그날 이벤트가 많습니다. 시작(초록)·마감(빨강)·발표(파랑) 세 종류로 나뉘며, 오늘 탭은 시작/마감/발표 내부 탭을 눌러 아래 목록을 종류별로 바꿔 보고 연간 탭은 연도를 골라 한 해를 세 표로 보여줍니다. 모바일에서 연간 표가 화면보다 넓으면 올해는 이번 달, 다른 해는 선택한 달 위치로 자동 스크롤됩니다. 연간 표에서 이벤트가 없는 칸은 채우지 않고 옅은 테두리만 표시하며, 지난 날짜 칸은 종류 색이 아니라 회색 농도로 건수를 표시합니다. 오늘 탭 목록 행을 누르면 모달 없이 이동 확인 후 이벤트 페이지로 이동하고, 주간/월간/연간 칸을 누르면 그날 이벤트 모달이 해당 종류 필터로 열립니다.',
            '날짜 칸 안에는 이벤트명 글자 없이 색 아이콘만 표시됩니다. 초록은 시작, 빨강은 마감, 파랑은 발표이고, 아이콘이 많으면 "+N건"으로 축약됩니다. 어떤 이벤트인지는 날짜를 눌러 모달에서 확인하세요.',
            '선택한 오늘/주간/월간/연간 탭, 오늘 탭의 전체/시작/마감/발표 칸, 날짜 모달의 종류 칩, 주간/월간에서 선택한 날짜 칸은 진한 테두리·배경색·체크 표시로 강조됩니다. 오늘 탭에서는 선택한 종류와 날짜(예: 마감 2026.12.21)가 칸과 목록 제목에 함께 표시됩니다. 목록 표 안에서도 선택한 종류의 날짜 줄만 종류 색 배경·왼쪽 색 막대·굵은 글자로 강조됩니다. 전체를 선택하면 어느 날짜 줄도 특별히 강조하지 않습니다.',
            '날짜를 누르면 그날의 이벤트가 표 형태 모달로 열립니다. 모달 위쪽 시작/마감/발표 칩을 눌러 종류별로 걸러 볼 수 있고(필터를 바꾸면 1페이지로 돌아갑니다), 목록은 모달 안에서 페이징으로 나눠 봅니다(모바일 페이지당 5개, 넓은 화면 8개). 오른쪽 위 X 버튼이나 바깥 영역을 눌러 닫을 수 있습니다. 즐겨찾기한 이벤트가 있는 날짜는 주간·월간 잔디 줄과 연간 표 칸에 별(★)로 표시됩니다. 즐겨찾기 별은 지난 날짜여도 노란색 마크로 표시됩니다(지난 날짜 칸 자체는 회색). 모달에서 즐겨찾기를 바꾸면 연간 표에도 바로 반영됩니다.',
            '캘린더에는 날짜가 있는 이벤트만 표시됩니다. 시작/마감/발표 중 일부 날짜만 확인된 이벤트는 있는 날짜 칸에 표시되고, 없는 날짜는 기간 표시의 색상 칸 안 흰색 ?/!와 추적중 또는 직접 확인 필요 문구로 구분됩니다. 날짜가 하나도 없는 이벤트는 캘린더에 넣지 않습니다.',
            '로그인하면 나타나는 "즐겨찾기만" 토글을 켜면 즐겨찾기 이벤트만 칸과 목록에 표시됩니다.',
          ]),
          _section('레이더 사용법', Icons.radar, const [
            '레이더는 화면 전체를 채우는 직사각형 패널로 표시됩니다. 마커는 카테고리 구역 없이 검색 태그·경품명·이벤트명이 비슷한 항목끼리 근처에 모여 배치되고, 중심에서의 거리는 남은 기간이 정합니다. 이미 시작된 이벤트는 지난 시작일이 회색 마커로 함께 찍혀 시작-마감-발표 연결이 보입니다. 즐겨찾기한 이벤트는 중심 쪽 메인 위치에 별(★)과 함께 배치됩니다. 마커 위치는 랜덤이 아니라 의미 유사도·남은 기간·즐겨찾기 여부로 결정돼 새로고침해도 같은 위치에 찍힙니다. 전체 필터에서는 이벤트마다 시작·마감·발표 마커가 찍혀 점선으로 이어지고, 종류 필터에서는 그 종류 마커만 찍힙니다. 날짜가 속한 링 구간이 가까울수록 날짜가 가깝고, 같은 구간 안에서는 마커들이 구간 전체에 골고루 퍼져 표시됩니다. 중심 쪽 사각형 테두리 구역은 오늘 영역으로, 가장 가까운 날짜가 오늘인 이벤트는 이 안에 찍힙니다. 왼쪽 위 범례는 전체·오늘 영역 뒤에 ■ 시작 ■ 마감 ■ 발표 ? 추적중 ! 확인 필요 한 줄로 표시됩니다. 날짜가 하나도 없는 이벤트는 바깥쪽 구간에 [?] 또는 [!] 사각 마커로 표시됩니다. 전체 필터에서는 같은 이벤트의 시작·마감·발표 마커를 가까운 위치에 찍어 수평·수직으로 직각으로 꺾이는 점선으로 연결합니다. 종류 필터는 복수 선택할 수 있고, 2개 이상 고르면 선택된 종류 마커끼리 같은 방식으로 연결하며, 1개만 고르면 연결선 없이 그 마커만 표시합니다.',
            '레이더 배경은 검은색이고, 마커는 전부 사각형입니다. 날짜가 있는 이벤트는 가장 가까운 날짜 종류 색상(시작 초록·마감 빨강·발표 파랑)으로 꽉 채우고, 날짜가 하나도 없는 이벤트는 초록 칸에 흰색 ?(추적중) 또는 빨강 칸에 흰색 !(직접 확인 필요)를 넣습니다. 지난 이벤트는 레이더에 표시하지 않습니다. 상품명·이벤트명은 마커를 눌렀을 때 모달에서 확인하세요.',
            '레이더 위쪽 검색창에서 엔터를 치거나 검색 버튼을 누르면 검색 결과만 마커로 남습니다(타이핑 중에는 바뀌지 않고 추천도 없습니다). 정확히 일치하는 결과가 없으면 비슷한 검색 결과를 보여주며, 검색을 지우거나 전체를 누르면 전체로 돌아옵니다. 레이더는 검은 배경에 오늘 기준점에서 사각형 파동이 퍼집니다. 왼쪽 범례(■ 시작 ■ 마감 ■ 발표 ? 추적중 ! 확인 필요)를 누르면 해당 항목만 걸러 보고 다시 누르면 해제됩니다. 시작·마감·발표는 복수 선택할 수 있습니다. 지난 이벤트는 레이더에 표시하지 않습니다. 범례 맨 앞 전체를 누르면 날짜 종류·추적중/직접 확인 필요·즐겨찾기 필터가 모두 해제되어 전체 상태로 돌아갑니다(기간 필터는 유지). 즐겨찾기를 누르면 즐겨찾기한 이벤트만 볼 수 있습니다(로그인 필요). 왼쪽 위 토글 버튼으로 필터 그룹 패널 전체를 접어 레이더를 넓게 볼 수 있고, 접힌 상태에서는 적용 중 필터 개수가 배지로 표시됩니다.',
            '날짜 선택은 오늘(오늘만)·내일(내일까지)·일주일(7일 이내, 기본값)·한달(한달 이내)·한달↑(한달 이상 날짜와 날짜 없는 항목)이며 복수 선택하면 선택한 구간들의 합집합을 표시합니다.',
            '핀치·마우스 휠로 확대/축소하고 드래그로 이동할 수 있습니다. 확대·이동 중에도 패널 배경색이 화면 전체를 채워 흰 여백이 드러나지 않습니다.',
            '사각 마커를 누르면 모달로 이벤트 상세가 열립니다. 모달 아래 이전/다음 버튼으로 탐지된 이벤트를 페이징해 넘겨 볼 수 있습니다. 오른쪽 위 X 버튼이나 바깥 영역을 눌러 닫을 수 있고, 모달에서 즐겨찾기와 이벤트 페이지 이동도 할 수 있습니다.',
          ]),
          _dateColorSection(),
          _section('추적중·직접 확인 필요', Icons.help_outline, const [
            '실제 경품명이 확인된 이벤트와 함께, 날짜를 아직 확인 중인 항목도 Search 검색 결과에 함께 나옵니다. 날짜가 없는 칸은 종류 색 배경에 흰색 ?/!를 넣고, 기간 줄에는 추적중 또는 직접 확인 필요로 표시됩니다.',
            '날짜를 아직 찾지 못해 수집·의미분석으로 계속 확인 중인 항목은 "추적중"으로 표시되고, 누락 칸에는 흰색 ?가 들어갑니다.',
            'robots.txt 제한으로 날짜를 확인하지 못했거나, 의미분석 후에도 응모 방법·기간·경품 근거가 부족한 항목은 "직접 확인 필요"로 표시되고, 누락 칸에는 흰색 !가 들어갑니다. 링크를 눌러 직접 확인하세요.',
            '날짜가 하나도 없는 이벤트는 캘린더에 표시하지 않고, 레이더에서는 [?] 또는 [!] 사각 마커로, Search·즐겨찾기 목록에서는 세 줄 모두 흰색 ?/! 아이콘으로 보입니다.',
            '의미분석이 주기적으로 원본을 읽어 빈 날짜·상품명을 채워 나갑니다.',
          ]),
          _section('즐겨찾기와 로그인', Icons.star, const [
            '별 아이콘을 누르면 즐겨찾기에 추가/해제됩니다. 로그인이 필요합니다. 같은 이벤트가 여러 건으로 나뉘어 있어도 하나를 즐겨찾기하면 동일 이벤트 전체가 함께 즐겨찾기되고, 해제할 때도 함께 해제됩니다. 여러 개가 한 번에 처리되면 "동일한 이벤트 N개가 함께 즐겨찾기 처리됐어요" 안내가 뜹니다. 즐겨찾기 목록에는 동일 이벤트가 한 건만 표시됩니다.',
            '로그인은 이메일/비밀번호 직접 입력 또는 Google 로그인을 쓸 수 있습니다.',
            '하단 즐겨찾기 탭은 로그인 전에는 희미하게 표시되고 누르면 로그인 안내가 뜹니다. 로그인하면 선명해지고, 오른쪽 위 회원정보 메뉴의 "즐겨찾기 관리"와 함께 거기서 즐겨찾기 목록을 모아 보고 별을 눌러 해제할 수 있습니다.',
            '이미 지난 즐겨찾기는 목록 아래쪽에 취소선과 회색, "만료됨" 배지로 표시됩니다.',
            '레이더·Search·캘린더의 "즐겨찾기만" 토글은 로그인 상태에서만 보이며, 켜면 즐겨찾기한 이벤트만 보입니다.',
          ]),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(children: [
                    Icon(Icons.link, color: Color(0xFF03C75A), size: 20),
                    SizedBox(width: 8),
                    Text('링크',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                  ]),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('RSS 피드'),
                    subtitle: const Text(rssUrl),
                    trailing: const Icon(Icons.open_in_new, size: 18),
                    onTap: () => launchUrl(Uri.parse(rssUrl)),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('개인정보처리방침'),
                    subtitle: const Text(
                        'https://devtoxa.github.io/drop_radar/privacy.html'),
                    trailing: const Icon(Icons.open_in_new, size: 18),
                    onTap: () => launchUrl(Uri.parse(
                        'https://devtoxa.github.io/drop_radar/privacy.html')),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// 이벤트 카드 (캘린더/레이더/즐겨찾기 공용)
// ─────────────────────────────────────────────────────────────
/// 카테고리별 아이콘/색상 (상품군 느낌)
(IconData, Color) categoryStyle(String category) {
  if (category.contains('PC') || category.contains('IT')) {
    return (Icons.computer, const Color(0xFF4F7CFF));
  }
  if (category.contains('가전') || category.contains('디지털')) {
    return (Icons.tv, const Color(0xFF7C5CFF));
  }
  if (category.contains('생활') || category.contains('식품')) {
    return (Icons.fastfood, const Color(0xFFFF8A3D));
  }
  if (category.contains('여행')) {
    return (Icons.flight_takeoff, const Color(0xFF00A8A8));
  }
  if (category.contains('뷰티') || category.contains('패션')) {
    return (Icons.spa, const Color(0xFFFF5C8A));
  }
  if (category.contains('문화')) {
    return (Icons.movie, const Color(0xFF9B59D0));
  }
  if (category.contains('자동차')) {
    return (Icons.directions_car, const Color(0xFF3D8BFD));
  }
  return (Icons.card_giftcard, const Color(0xFF00B578));
}

// ─────────────────────────────────────────────────────────────
// 2) Search 뷰: 상단 검색 영역 아래에 이벤트 목록이 바로 이어진다.
//    검색하면 같은 화면에서 목록이 검색 결과로 바뀐다.
//    목록 컬럼: ★ | 경품명/이벤트명 | 기간(■ 시작/마감/발표 3줄), 페이지당 8개
// ─────────────────────────────────────────────────────────────
class SearchView extends StatefulWidget {
  const SearchView({
    super.key,
    required this.events,
    required this.feedIds,
    required this.favoriteIds,
    required this.isLoggedIn,
    required this.onToggleFavorite,
    required this.onRefresh,
    required this.onLogin,
  });

  final List<PrizeEvent> events; // 피드 + 만료 즐겨찾기 병합본
  final Set<String> feedIds;
  final Set<String> favoriteIds;
  final bool isLoggedIn;
  final void Function(PrizeEvent) onToggleFavorite;
  final Future<void> Function() onRefresh;
  final VoidCallback onLogin;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  static const _pageSize = 8;

  @override
  void didUpdateWidget(SearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 로그아웃하면 숨겨지는 "즐겨찾기만" 필터도 함께 끈다.
    if (!widget.isLoggedIn && _favoritesOnly) _favoritesOnly = false;
  }

  final _searchCtrl = TextEditingController();
  // 검색어가 생기면 헤더의 로고 영역이 접혀 위젯 트리 위치가 바뀌는데,
  // 키가 없으면 검색창이 재생성돼 포커스가 풀리고 다음 글자를 못 친다.
  // GlobalKey로 State와 FocusNode를 그대로 유지한다.
  final _searchFieldKey = GlobalKey();
  final _scrollCtrl = ScrollController();
  String _query = ''; // 엔터/검색 버튼을 눌렀을 때만 반영
  String? _category;
  bool _favoritesOnly = false;
  int _page = 0;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _setQuery(String q) {
    _searchCtrl.text = q;
    _searchCtrl.selection = TextSelection.collapsed(offset: q.length);
    setState(() {
      _query = q;
      _page = 0;
    });
  }

  /// 상단 검색 영역. 검색 전에는 로고+큰 검색창(구글 느낌),
  /// 검색 후에는 로고를 접고 검색창+결과 안내만 남겨 목록을 넓게 본다.
  Widget _searchHeader(String q, int total,
      {bool hasRecommendations = false, bool isSimilar = false}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, q.isEmpty ? 20 : 14, 16, 4),
      child: Column(
        children: [
          if (q.isEmpty) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.asset('assets/icon.png',
                      width: 48, height: 48, fit: BoxFit.cover),
                ),
                const SizedBox(width: 12),
                Text('DropRadar',
                    style: TextStyle(
                        fontSize: isCompactWidth(context) ? 26 : 32,
                        fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 6),
            Center(
              child: Text('어떤 경품을 찾고 계세요?',
                  style: TextStyle(fontSize: 14, color: Colors.grey.shade600)),
            ),
            const SizedBox(height: 16),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SearchField(
                  key: _searchFieldKey,
                  controller: _searchCtrl,
                  hintText: isCompactWidth(context)
                      ? '경품 검색 (예: 폰, 상품권)'
                      : '상품명·이벤트·카테고리 검색 (예: 폰, 상품권)',
                  onSubmitted: _setQuery,
                  onCleared: () => _setQuery(''),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => _setQuery(_searchCtrl.text.trim()),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0F0F0F),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                child: const Text('검색',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (q.isNotEmpty)
            Row(
              children: [
                Expanded(
                  child: Text(
                    total == 0
                        ? hasRecommendations
                            ? '"$q" 검색 결과가 0건이에요. 다른 경품을 추천해줄게요.'
                            : '"$q" 검색 결과가 0건이에요.'
                        : isSimilar
                            ? '"$q"와 정확히 일치하는 결과가 없어 비슷한 검색 결과 $total건을 보여줘요.'
                            : '"$q" 관련 $total건 · 관련도 순',
                    style:
                        TextStyle(fontSize: 13.5, color: Colors.grey.shade600),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _setQuery(''),
                  icon: const Icon(Icons.close, size: 16),
                  label: const Text('검색 지우기'),
                ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim();
    final base = widget.events.where((e) {
      // 실제 경품 없는 항목은 숨긴다. 단, 이미 즐겨찾기한 항목은
      // 해제/만료 확인을 위해 "즐겨찾기만"에서만 예외로 보여준다.
      if (!e.hasActualPrize && !_favoritesOnly) return false;
      if (_category != null && e.category != _category) return false;
      if (_favoritesOnly && !widget.favoriteIds.contains(e.id)) return false;
      return true;
    }).toList();
    // 검색 실행 시 먼저 키워드 정확 일치를 찾고, 정확히 일치하는
    // 결과가 없으면 search_tags·동의어·초성·유사도로 찾은 비슷한
    // 결과를 보여준다. 단, 카테고리·즐겨찾기 필터가 걸린 상태에서는
    // 비슷한 결과를 띄우지 않고 0건으로만 표시한다.
    // 지난 이벤트는 회색으로 표시하고 목록 아래쪽으로 보낸다.
    final searchResults =
        q.isEmpty ? const <SearchResult>[] : semanticSearch(base, q);
    final exactResults = searchResults.where((r) => r.exact).toList();
    final similarResults = searchResults.where((r) => !r.exact).toList();
    final filterActive = _category != null || _favoritesOnly;
    final isSimilar = q.isNotEmpty &&
        exactResults.isEmpty &&
        similarResults.isNotEmpty &&
        !filterActive;
    List<PrizeEvent> ordered(List<SearchResult> rs) {
      final events = rs.map((r) => r.event).toList();
      return [
        ...events.where((e) => !isExpiredEvent(e, widget.feedIds)),
        ...events.where((e) => isExpiredEvent(e, widget.feedIds)),
      ];
    }

    final filtered = q.isEmpty
        ? (base
          ..sort((a, b) {
            final ae = isExpiredEvent(a, widget.feedIds);
            final be = isExpiredEvent(b, widget.feedIds);
            if (ae != be) return ae ? 1 : -1;
            return compareByEnd(a, b);
          }))
        : exactResults.isNotEmpty
            ? ordered(exactResults)
            : isSimilar
                ? ordered(similarResults)
                : const <PrizeEvent>[];

    // 검색 0건이면 마감 임박순 다른 경품을 추천으로 보여준다.
    // 단, 카테고리·즐겨찾기 필터가 걸린 상태에서는 추천 목록을 띄우지 않는다.
    // (검색어+카테고리를 함께 적용한 결과가 0건인데 카테고리 상품 목록이
    //  추천인 것처럼 뜨는 것을 막는다.)
    final recommendations = (q.isNotEmpty &&
            filtered.isEmpty &&
            _category == null &&
            !_favoritesOnly)
        ? (widget.events
                .where((e) =>
                    e.hasActualPrize && !isExpiredEvent(e, widget.feedIds))
                .toList()
              ..sort(compareByEnd))
            .take(8)
            .toList()
        : const <PrizeEvent>[];
    final total = filtered.length;
    final totalPages = total == 0 ? 1 : (total + _pageSize - 1) ~/ _pageSize;
    final page = _page.clamp(0, totalPages - 1);
    final start = page * _pageSize;
    final pageItems = filtered.skip(start).take(_pageSize).toList();

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Column(
          children: [
            // 검색 영역부터 목록 행까지 한 스크롤로 이어진다.
            // 추천 박스가 떠도 화면이 넘치지 않고, 아래로 내리면
            // 검색 영역이 접히듯 지나가 목록만 넓게 보인다.
            Expanded(
              child: RefreshIndicator(
                onRefresh: widget.onRefresh,
                child: Scrollbar(
                  controller: _scrollCtrl,
                  thumbVisibility: true,
                  child: CustomScrollView(
                    controller: _scrollCtrl,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          children: [
                            _searchHeader(q, total,
                                hasRecommendations: recommendations.isNotEmpty,
                                isSimilar: isSimilar),
                            const SizedBox(height: 6),
                            EventFilterBar(
                              categories: categoriesOf(
                                widget.events
                                    .where(
                                      (e) =>
                                          e.hasActualPrize ||
                                          (_favoritesOnly &&
                                              widget.favoriteIds
                                                  .contains(e.id)),
                                    )
                                    .toList(),
                              ),
                              category: _category,
                              favoritesOnly: _favoritesOnly,
                              showFavorites: widget.isLoggedIn,
                              onCategory: (c) => setState(() {
                                _category = c;
                                _page = 0;
                              }),
                              onFavoritesOnly: (v) {
                                if (v && !widget.isLoggedIn) {
                                  widget.onLogin();
                                  return;
                                }
                                setState(() {
                                  _favoritesOnly = v;
                                  _page = 0;
                                });
                              },
                            ),
                            const SizedBox(height: 12),
                            if (isCompactWidth(context))
                              const Padding(
                                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: DateLegend(compact: true),
                                ),
                              ),
                            Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: isCompactWidth(context) ? 10 : 16,
                              ),
                              child: _listHeader(),
                            ),
                          ],
                        ),
                      ),
                      if (pageItems.isEmpty && recommendations.isNotEmpty) ...[
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                            child: Text(
                              '다른 경품을 추천해줄게요',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: Colors.grey.shade800,
                              ),
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompactWidth(context) ? 10 : 16,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (_, i) => _listRow(recommendations[i]),
                              childCount: recommendations.length,
                            ),
                          ),
                        ),
                      ] else if (isSimilar && pageItems.isNotEmpty) ...[
                        const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(16, 4, 16, 10),
                            child: Text(
                              '비슷한 검색 결과',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF03A94D),
                              ),
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompactWidth(context) ? 10 : 16,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (_, i) => _listRow(pageItems[i]),
                              childCount: pageItems.length,
                            ),
                          ),
                        ),
                      ] else if (pageItems.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Center(
                              child: Text(
                                _favoritesOnly
                                    ? '즐겨찾기가 없습니다.\n별을 눌러 추가해보세요.'
                                    : '표시할 이벤트가 없습니다.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompactWidth(context) ? 10 : 16,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (_, i) => _listRow(pageItems[i]),
                              childCount: pageItems.length,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            _pagingBar(total, page, totalPages, start, pageItems.length),
          ],
        ),
      ),
    );
  }

  Widget _headerCell(String text, {int flex = 1, bool center = false}) {
    return Expanded(
      flex: flex,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        decoration: const BoxDecoration(
          color: headerGreen,
          border: Border(right: BorderSide(color: Color(0xFFBFE6CF))),
        ),
        child: Text(
          text,
          textAlign: center ? TextAlign.center : TextAlign.left,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
        ),
      ),
    );
  }

  Widget _listHeader() {
    final compact = isCompactWidth(context);
    return Container(
      decoration: BoxDecoration(
        color: headerGreen,
        border: Border.all(color: const Color(0xFFBFE6CF)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: compact ? 40 : 46,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: const BoxDecoration(
                color: headerGreen,
                border: Border(right: BorderSide(color: Color(0xFFBFE6CF))),
              ),
              child: const Icon(Icons.star, size: 17, color: favoriteStarColor),
            ),
          ),
          _headerCell(compact ? '경품/이벤트' : '경품명 / 이벤트명', flex: 6),
          _headerCell('기간', flex: 3),
        ],
      ),
    );
  }

  Widget _listRow(PrizeEvent e) {
    final compact = isCompactWidth(context);
    final isFav = widget.favoriteIds.contains(e.id);
    final name = prizeLabel(e);
    final sub = e.displayName != name ? e.displayName : e.category;
    final expired = isExpiredEvent(e, widget.feedIds);
    // 캘린더 모달처럼 지난 날짜가 하나라도 있으면 행 전체를 회색으로.
    // 기간 줄은 지난 날짜만 회색이고 남은 마감·발표는 색상을 유지한다.
    final pastRow = expired; // 기간이 남은 이벤트는 취소선·회색 없이 표시
    return Opacity(
      opacity: pastRow ? 0.65 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: pastRow ? Colors.grey.shade100 : Colors.white,
          border: const Border(
            left: BorderSide(color: Color(0xFFE3E3E6)),
            right: BorderSide(color: Color(0xFFE3E3E6)),
            bottom: BorderSide(color: Color(0xFFE3E3E6)),
          ),
        ),
        child: InkWell(
          onTap: () => openEventLink(context, e),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: isCompactWidth(context) ? 40 : 46,
                  child: Container(
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      border:
                          Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                    ),
                    child: IconButton(
                      icon: Icon(
                        isFav ? Icons.star : Icons.star_border,
                        color: isFav ? favoriteStarColor : Colors.grey,
                      ),
                      tooltip: isFav ? '즐겨찾기 삭제' : '즐겨찾기 추가',
                      onPressed: () => widget.onToggleFavorite(e),
                    ),
                  ),
                ),
                Expanded(
                  flex: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: const BoxDecoration(
                      border:
                          Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: isCompactWidth(context) ? 14 : 15,
                                  height: 1.3,
                                  fontWeight: FontWeight.w600,
                                  color: pastRow ? Colors.grey.shade500 : null,
                                  decoration: pastRow
                                      ? TextDecoration.lineThrough
                                      : null,
                                ),
                              ),
                            ),
                            if (expired) ...[
                              const SizedBox(width: 6),
                              const ExpiredBadge(),
                            ],
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          sub,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.3,
                            color: Colors.grey.shade600,
                            decoration:
                                pastRow ? TextDecoration.lineThrough : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: PeriodLines(event: e, dimmed: expired),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pagingBar(int total, int page, int totalPages, int start, int count) {
    // 현재 페이지 주변 최대 5개 번호만 표시
    var first = page - 2;
    if (first < 0) first = 0;
    var last = first + 4;
    if (last > totalPages - 1) last = totalPages - 1;
    if (last - first < 4) first = math.max(0, last - 4);

    Widget pageButton(int p) {
      final selected = p == page;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: selected
            ? FilledButton(
                onPressed: () => setState(() => _page = p),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0F0F0F),
                  minimumSize: Size(
                    isCompactWidth(context) ? 34 : 38,
                    38,
                  ),
                  padding: EdgeInsets.zero,
                ),
                child: Text('${p + 1}'),
              )
            : OutlinedButton(
                onPressed: () => setState(() => _page = p),
                style: OutlinedButton.styleFrom(
                  minimumSize: Size(
                    isCompactWidth(context) ? 34 : 38,
                    38,
                  ),
                  padding: EdgeInsets.zero,
                ),
                child: Text('${p + 1}'),
              ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 좁은 화면에서 페이지 버튼이 넘치면 가로 스크롤로 전부 볼 수 있게 한다.
          Center(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left),
                    tooltip: '이전 페이지',
                    onPressed: page > 0
                        ? () => setState(() => _page = page - 1)
                        : null,
                  ),
                  for (var p = first; p <= last; p++) pageButton(p),
                  IconButton(
                    icon: const Icon(Icons.chevron_right),
                    tooltip: '다음 페이지',
                    onPressed: page < totalPages - 1
                        ? () => setState(() => _page = page + 1)
                        : null,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            total == 0
                ? '총 0건'
                : '총 $total건 · ${start + 1}-${start + count} / $total',
            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// 즐겨찾기 관리 뷰: 표 형태 목록, 지난 것은 취소선+회색+만료됨 배지
// ─────────────────────────────────────────────────────────────
class FavoritesView extends StatelessWidget {
  const FavoritesView({
    super.key,
    required this.events,
    required this.feedIds,
    required this.favoriteIds,
    required this.isLoggedIn,
    required this.onToggleFavorite,
    required this.onRefresh,
    required this.onLogin,
  });

  final List<PrizeEvent> events; // 피드 + 만료 즐겨찾기 병합본
  final Set<String> feedIds; // 상품명 필터 전 전체 피드 guid
  final Set<String> favoriteIds;
  final bool isLoggedIn;
  final void Function(PrizeEvent) onToggleFavorite;
  final Future<void> Function() onRefresh;
  final VoidCallback onLogin;

  bool _isPast(PrizeEvent e, DateTime today) =>
      isExpiredEvent(e, feedIds, today);

  @override
  Widget build(BuildContext context) {
    if (!isLoggedIn) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.star_border, size: 56, color: Colors.grey.shade400),
              const SizedBox(height: 16),
              const Text(
                '즐겨찾기 관리는 로그인이 필요합니다.',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                '로그인하면 즐겨찾기한 경품을 모아 보고\n별을 눌러 해제할 수 있습니다.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey.shade600, height: 1.4),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: onLogin,
                icon: const Icon(Icons.login, size: 18),
                label: const Text('로그인'),
              ),
            ],
          ),
        ),
      );
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // 상품명이 없는 즐겨찾기도 여기서 볼 수 있게 병합본에서 고른다.
    // 동일 이벤트 그룹은 대표 하나만 보여 중복을 막는다.
    final favorites = dedupeSameEvents(
      events.where((e) => favoriteIds.contains(e.id)).toList(),
      events,
    )..sort((a, b) {
        final ap = _isPast(a, today), bp = _isPast(b, today);
        if (ap != bp) return ap ? 1 : -1; // 지난 것은 아래로
        if (ap) {
          // 지난 것끼리는 최근에 끝난 것부터
          final ae = a.endDate, be = b.endDate;
          if (ae == null && be == null) return 0;
          if (ae == null) return 1;
          if (be == null) return -1;
          return be.compareTo(ae);
        }
        return compareByEnd(a, b); // 마감 임박순
      });
    final pastCount = favorites.where((e) => _isPast(e, today)).length;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  const Icon(Icons.star, color: favoriteStarColor, size: 22),
                  const Text(
                    '즐겨찾기 관리',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '전체 ${favorites.length} · 진행 '
                    '${favorites.length - pastCount} · 지난 것 $pastCount건',
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
                  ),
                  if (isCompactWidth(context)) const DateLegend(compact: true),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isCompactWidth(context) ? 10 : 16,
              ),
              child: _header(context),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: onRefresh,
                child: favorites.isEmpty
                    ? ListView(
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(32),
                            child: Center(
                              child: Text(
                                '즐겨찾기가 없습니다.\n별을 눌러 추가해보세요.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.grey.shade600),
                              ),
                            ),
                          ),
                        ],
                      )
                    : ListView.builder(
                        padding: EdgeInsets.fromLTRB(
                          isCompactWidth(context) ? 10 : 16,
                          0,
                          isCompactWidth(context) ? 10 : 16,
                          16,
                        ),
                        itemCount: favorites.length,
                        itemBuilder: (_, i) =>
                            _row(context, favorites[i], today),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _headerCell(String text, {int flex = 1}) {
    return Expanded(
      flex: flex,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        decoration: const BoxDecoration(
          color: headerGreen,
          border: Border(right: BorderSide(color: Color(0xFFBFE6CF))),
        ),
        child: Text(
          text,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final compact = isCompactWidth(context);
    return Container(
      decoration: BoxDecoration(
        color: headerGreen,
        border: Border.all(color: const Color(0xFFBFE6CF)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: compact ? 40 : 46,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: const BoxDecoration(
                color: headerGreen,
                border: Border(right: BorderSide(color: Color(0xFFBFE6CF))),
              ),
              child: const Icon(Icons.star, size: 17, color: favoriteStarColor),
            ),
          ),
          _headerCell(compact ? '경품/이벤트' : '경품명 / 이벤트명', flex: 6),
          _headerCell('기간', flex: 3),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, PrizeEvent e, DateTime today) {
    final past = _isPast(e, today);
    final name = prizeLabel(e);
    final sub = e.displayName != name ? e.displayName : e.category;
    final nameStyle = TextStyle(
      fontSize: isCompactWidth(context) ? 14 : 15,
      height: 1.3,
      fontWeight: FontWeight.w600,
      color: past ? Colors.grey.shade500 : null,
      decoration: past ? TextDecoration.lineThrough : null,
    );
    final subStyle = TextStyle(
      fontSize: 12.5,
      height: 1.3,
      color: Colors.grey.shade500,
      decoration: past ? TextDecoration.lineThrough : null,
    );
    return Container(
      decoration: BoxDecoration(
        color: past ? Colors.grey.shade100 : Colors.white,
        border: const Border(
          left: BorderSide(color: Color(0xFFE3E3E6)),
          right: BorderSide(color: Color(0xFFE3E3E6)),
          bottom: BorderSide(color: Color(0xFFE3E3E6)),
        ),
      ),
      child: InkWell(
        onTap: () => openEventLink(context, e),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: isCompactWidth(context) ? 40 : 46,
                child: Container(
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    border: Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                  ),
                  child: IconButton(
                    icon: Icon(
                      Icons.star,
                      color: favoriteStarColor,
                    ),
                    tooltip: '즐겨찾기 해제',
                    onPressed: () => onToggleFavorite(e),
                  ),
                ),
              ),
              Expanded(
                flex: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  decoration: const BoxDecoration(
                    border: Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: nameStyle,
                            ),
                          ),
                          if (past) ...[
                            const SizedBox(width: 6),
                            const ExpiredBadge(),
                          ],
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        sub,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: subStyle,
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  child: PeriodLines(event: e, dimmed: past),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// 3) 캘린더 뷰: 오늘/주간/월간/연간 탭. 모든 보기를 잔디 형태로 통일한다.
//    칸 색이 진할수록 그날 이벤트가 많고, 시작/마감/발표 세 종류로 나눠 보여준다.
// ─────────────────────────────────────────────────────────────
enum _CalendarMode { today, weekly, monthly, yearly }

class CalendarView extends StatefulWidget {
  const CalendarView({
    super.key,
    required this.events,
    required this.feedIds,
    required this.favoriteIds,
    required this.isLoggedIn,
    required this.onToggleFavorite,
    required this.onLogin,
  });

  final List<PrizeEvent> events; // 피드 + 피드에서 사라진 즐겨찾기 병합본
  final Set<String> feedIds; // 삭제(피드에서 사라짐) 판정용
  final Set<String> favoriteIds;
  final bool isLoggedIn;
  final void Function(PrizeEvent) onToggleFavorite;
  final VoidCallback onLogin;

  @override
  State<CalendarView> createState() => _CalendarViewState();
}

class _CalendarViewState extends State<CalendarView> {
  late DateTime _selected;
  _CalendarMode _mode = _CalendarMode.monthly;

  bool get _weekly => _mode == _CalendarMode.weekly;
  bool get _todayMode => _mode == _CalendarMode.today;
  bool get _yearly => _mode == _CalendarMode.yearly;
  late int _year; // 연간 보기 연도 필터
  bool _favoritesOnly = false;
  // 연간 잔디 표(시작/마감/발표) 가로 스크롤: 모바일에서 해당 월이
  // 보이도록 자동 이동시키기 위해 표마다 컨트롤러를 둔다.
  final _scrollCtrl = ScrollController();
  final Map<String, ScrollController> _grassScrollCtrls = {};
  final Map<String, String> _grassScrolledKey = {};
  String _todayType = 'all'; // 오늘 내부 탭: all/start/end/announce
  int _todayPage = 0;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selected = DateTime(now.year, now.month, now.day);
    _year = now.year;
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    for (final c in _grassScrollCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(CalendarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 로그아웃하면 숨겨지는 "즐겨찾기만" 필터도 함께 끈다.
    if (!widget.isLoggedIn && _favoritesOnly) _favoritesOnly = false;
  }

  bool _sameDay(DateTime? a, DateTime b) =>
      a != null && a.year == b.year && a.month == b.month && a.day == b.day;

  void _move(int dir) {
    if (_todayMode) return;
    setState(() {
      if (_yearly) {
        _year += dir;
        _selected =
            DateTime(_year, _selected.month, _selected.day.clamp(1, 28));
        return;
      }
      _selected = _weekly
          ? _selected.add(Duration(days: 7 * dir))
          : DateTime(
              _selected.year,
              _selected.month + dir,
              _selected.day.clamp(1, 28),
            );
    });
  }

  /// 화면에 보여줄 날짜 칸 목록 (null = 빈 칸)
  List<DateTime?> _visibleDays() {
    if (_weekly) {
      final sunday = _selected.subtract(Duration(days: _selected.weekday % 7));
      return [for (var i = 0; i < 7; i++) sunday.add(Duration(days: i))];
    }
    final first = DateTime(_selected.year, _selected.month, 1);
    final daysInMonth = DateTime(_selected.year, _selected.month + 1, 0).day;
    final leadBlanks = first.weekday % 7;
    return [
      for (var i = 0; i < leadBlanks; i++) null,
      for (var d = 1; d <= daysInMonth; d++)
        DateTime(_selected.year, _selected.month, d),
    ];
  }

  String get _title {
    if (_todayMode) {
      final now = DateTime.now();
      return '오늘 ${now.month}월 ${now.day}일';
    }
    if (_yearly) return '$_year년';
    if (!_weekly) return '${_selected.year}년 ${_selected.month}월';
    final days = _visibleDays();
    final a = days.first!, b = days.last!;
    return '${a.month}월 ${a.day}일 ~ ${b.month}월 ${b.day}일';
  }

  @override
  Widget build(BuildContext context) {
    final days = _visibleDays();
    // "즐겨찾기만" 켜면 날짜 점과 선택 날짜 목록 모두 즐겨찾기만 표시
    // 캘린더에는 날짜 있는 항목만 표시한다. 날짜가 하나도 없는 항목은
    // 넣지 않고, 일부 날짜만 있는 항목은 있는 날짜로 표시한다.
    final datedEvents = widget.events.where((e) => e.hasAnyDate).toList();
    final visibleEvents = _favoritesOnly
        ? datedEvents.where((e) => widget.favoriteIds.contains(e.id)).toList()
        : datedEvents;
    // 날짜별 (이벤트, 날짜 종류 색) 목록을 미리 모아 셀마다 전체를 다시 훑지 않는다.
    // 셀 안에는 이 목록을 색 아이콘만으로 보여준다 (이름은 모달에서 확인).
    final entriesByDay = <String, List<(PrizeEvent, Color)>>{};
    void addEntry(DateTime? d, PrizeEvent e, Color c) {
      if (d == null) return;
      final key = '${d.year}-${d.month}-${d.day}';
      (entriesByDay[key] ??= []).add((e, c));
    }

    for (final e in visibleEvents) {
      // 마감(빨강)을 먼저 보여줘 급한 날짜가 셀 위쪽에 오게 한다.
      addEntry(e.endDate, e, endColor);
      addEntry(e.startDate, e, startColor);
      addEntry(e.announceDate, e, announceColor);
    }
    // 달력만 크게 보여주고, 날짜를 누르면 그날 이벤트를 표 모달로 띄운다.
    // (모바일/태블릿/PC 모두 목록이 화면 밖으로 밀려 안 보이는 문제 방지)
    // 내용이 화면 높이를 넘으면 스크롤로 전부 볼 수 있게 스크롤바를 보인다.
    return Scrollbar(
      controller: _scrollCtrl,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _scrollCtrl,
        padding: EdgeInsets.fromLTRB(
          isCompactWidth(context) ? 6 : 12,
          12,
          isCompactWidth(context) ? 6 : 12,
          16,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _calendarPanel(context, days, entriesByDay, visibleEvents),
                const SizedBox(height: 10),
                Text(
                  _todayMode
                      ? '행을 누르면 이동 확인 후 원본 이벤트 페이지가 열립니다.'
                      : _yearly
                          ? '칸을 누르면 그날의 이벤트가 종류 필터와 함께 모달로 열립니다.'
                          : '날짜를 누르면 그날의 이벤트가 모달로 열립니다.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 컨트롤(제목/이동/오늘·주간·월간·연간 탭/즐겨찾기/범례)과 날짜 격자를 한 카드에 모은다.
  Widget _calendarPanel(
    BuildContext context,
    List<DateTime?> days,
    Map<String, List<(PrizeEvent, Color)>> entriesByDay,
    List<PrizeEvent> visibleEvents,
  ) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  tooltip: _yearly
                      ? '지난 해'
                      : _weekly
                          ? '지난주'
                          : '지난 달',
                  visualDensity: VisualDensity.compact,
                  onPressed: _todayMode ? null : () => _move(-1),
                ),
                Expanded(
                  child: Text(
                    _title,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  tooltip: _yearly
                      ? '다음 해'
                      : _weekly
                          ? '다음주'
                          : '다음 달',
                  visualDensity: VisualDensity.compact,
                  onPressed: _todayMode ? null : () => _move(1),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                SegmentedButton<_CalendarMode>(
                  style: SegmentedButton.styleFrom(
                    minimumSize: const Size(52, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    visualDensity: VisualDensity.compact,
                    selectedBackgroundColor: theme.colorScheme.primary,
                    selectedForegroundColor: Colors.white,
                    side: BorderSide(
                      color: theme.colorScheme.primary,
                      width: 1.6,
                    ),
                  ),
                  segments: const [
                    ButtonSegment(
                      value: _CalendarMode.today,
                      label: Text('오늘', softWrap: false),
                    ),
                    ButtonSegment(
                      value: _CalendarMode.weekly,
                      label: Text('주간', softWrap: false),
                    ),
                    ButtonSegment(
                      value: _CalendarMode.monthly,
                      label: Text('월간', softWrap: false),
                    ),
                    ButtonSegment(
                      value: _CalendarMode.yearly,
                      label: Text('연간', softWrap: false),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (s) => setState(() {
                    _mode = s.first;
                    if (_todayMode) {
                      final now = DateTime.now();
                      _selected = DateTime(now.year, now.month, now.day);
                    }
                    if (_yearly) _year = _selected.year;
                  }),
                ),
                if (_yearly) _yearFilter(visibleEvents),
                _favoritesButton(),
              ],
            ),
            const SizedBox(height: 10),
            if (_todayMode)
              _todayList(visibleEvents)
            else if (_yearly)
              _yearlyView(visibleEvents)
            else ...[
              Row(
                children: [
                  for (final (i, d)
                      in ['일', '월', '화', '수', '목', '금', '토'].indexed)
                    Expanded(
                      child: Center(
                        child: Text(
                          d,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: i == 0
                                ? endColor
                                : i == 6
                                    ? announceColor
                                    : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              LayoutBuilder(
                builder: (context, c) {
                  // 셀 안에는 색 아이콘만 들어가므로 높이를 낮춰 화면을 최적화한다.
                  final cellW = c.maxWidth / 7;
                  final cellH = _weekly
                      ? (cellW * 1.15).clamp(84.0, 122.0)
                      : (cellW * 1.0).clamp(72.0, 104.0);
                  return GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 7,
                      mainAxisExtent: cellH,
                    ),
                    itemCount: days.length,
                    itemBuilder: (_, i) => _dayCell(
                      context,
                      days[i],
                      entriesByDay,
                      visibleEvents,
                      cellW,
                      cellH,
                    ),
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 잔디 칸 색: 건수가 많을수록 진해진다 (오늘/주간/월간/연간 공통).
  /// 지난 날짜 칸은 종류 색 대신 회색 농도로 표시한다.
  Color _grassColor(
    BuildContext context,
    Color color,
    int n, {
    bool past = false,
  }) {
    if (n == 0) {
      return Theme.of(context).colorScheme.surfaceContainerHighest;
    }
    final alpha = n == 1
        ? 0.28
        : n == 2
            ? 0.48
            : n <= 4
                ? 0.72
                : 1.0;
    return (past ? expiredColor : color).withValues(alpha: alpha);
  }

  bool _isPastDay(DateTime day) {
    final now = DateTime.now();
    return DateTime(
      day.year,
      day.month,
      day.day,
    ).isBefore(DateTime(now.year, now.month, now.day));
  }

  /// 연간 보기 연도 필터: 이벤트 날짜에 있는 연도 + 올해를 고를 수 있다.
  Widget _yearFilter(List<PrizeEvent> visibleEvents) {
    final years = <int>{DateTime.now().year, _year};
    for (final e in visibleEvents) {
      for (final d in [e.startDate, e.endDate, e.announceDate]) {
        if (d != null) years.add(d.year);
      }
    }
    final sorted = years.toList()..sort((a, b) => b.compareTo(a));
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        border: Border.all(
          color: Theme.of(context).colorScheme.primary,
          width: 2,
        ),
        borderRadius: BorderRadius.circular(17),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: _year,
          isDense: true,
          items: [
            for (final y in sorted)
              DropdownMenuItem(
                value: y,
                child: Text(
                  '$y년',
                  style: TextStyle(
                    fontWeight: y == _year ? FontWeight.w900 : null,
                  ),
                ),
              ),
          ],
          onChanged: (y) {
            if (y == null) return;
            setState(() {
              _year = y;
              _selected =
                  DateTime(y, _selected.month, _selected.day.clamp(1, 28));
            });
          },
        ),
      ),
    );
  }

  /// 연간 보기: GitHub 잔디 형태를 시작/마감/발표 세 표로 나눠 보여준다.
  Widget _yearlyView(List<PrizeEvent> visibleEvents) {
    // 종류별 날짜 → 건수. 즐겨찾기만 토글이 켜지면 visibleEvents가
    // 이미 즐겨찾기만으로 걸러져 건수·색 농도도 즐겨찾기 기준이다.
    final counts = <String, Map<String, int>>{
      'start': {},
      'end': {},
      'announce': {},
    };
    final favoriteCounts = <String, Map<String, int>>{
      'start': {},
      'end': {},
      'announce': {},
    };
    void bump(String type, DateTime? d, {required bool favorite}) {
      if (d == null || d.year != _year) return;
      final key = '${d.month}-${d.day}';
      counts[type]![key] = (counts[type]![key] ?? 0) + 1;
      if (favorite) {
        favoriteCounts[type]![key] = (favoriteCounts[type]![key] ?? 0) + 1;
      }
    }

    for (final e in visibleEvents) {
      // favoriteIds는 동일 이벤트 그룹까지 확장된 집합이라
      // 병합된 중복 항목의 날짜에도 별이 함께 표시된다.
      final favorite = widget.favoriteIds.contains(e.id);
      bump('start', e.startDate, favorite: favorite);
      bump('end', e.endDate, favorite: favorite);
      bump('announce', e.announceDate, favorite: favorite);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _grassTable('start', '시작', startColor, counts['start']!,
            favoriteCounts['start']!, visibleEvents),
        const SizedBox(height: 18),
        _grassTable('end', '마감', endColor, counts['end']!,
            favoriteCounts['end']!, visibleEvents),
        const SizedBox(height: 18),
        _grassTable(
          'announce',
          '발표',
          announceColor,
          counts['announce']!,
          favoriteCounts['announce']!,
          visibleEvents,
        ),
      ],
    );
  }

  Widget _grassTable(
    String type,
    String label,
    Color color,
    Map<String, int> counts,
    Map<String, int> favoriteCounts,
    List<PrizeEvent> visibleEvents,
  ) {
    final theme = Theme.of(context);
    final total = counts.values.fold(0, (a, b) => a + b);
    final jan1 = DateTime(_year, 1, 1);
    final firstSunday = jan1.subtract(Duration(days: jan1.weekday % 7));
    final dec31 = DateTime(_year, 12, 31);
    final weeks = (dec31.difference(firstSunday).inDays ~/ 7) + 1;
    // 연간 표 지난 날짜 칸은 종류 색이 아니라 회색 농도로 건수를
    // 표시한다. 이벤트가 없는 칸은 채우지 않고 옅은 테두리만 표시한다.
    Color cellColor(int n, {bool past = false}) => n == 0
        ? Colors.transparent
        : _grassColor(context, color, n, past: past);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 좁은 화면에서 제목이 한 줄을 넘으면 잘리지 않게 다음 줄로 넘긴다.
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _typeChip(color, label),
            Text(
              '$_year년 $label $total건',
              style: TextStyle(
                fontSize: 12.5,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, c) {
            const labelW = 30.0;
            const gap = 2.0;
            // 화면이 넓으면 칸을 키우고, 좁으면 최소 크기로 가로 스크롤한다.
            final cell = ((c.maxWidth - labelW) / weeks - gap).clamp(8.0, 14.0);
            final step = cell + gap;
            final gridW = labelW + weeks * step;
            // 월 라벨: 그 달 1일이 속한 주 열 위치에 표시
            final monthCols = <int, int>{};
            for (var m = 1; m <= 12; m++) {
              final col =
                  DateTime(_year, m, 1).difference(firstSunday).inDays ~/ 7;
              monthCols[col] = m;
            }
            final content = SizedBox(
              width: gridW,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 16,
                    child: Stack(
                      children: [
                        for (final entry in monthCols.entries)
                          Positioned(
                            left: labelW + entry.key * step,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                              ),
                              decoration: entry.value ==
                                      (_year == DateTime.now().year
                                          ? DateTime.now().month
                                          : _selected.month)
                                  ? BoxDecoration(
                                      color: theme.colorScheme.primaryContainer,
                                      border: Border.all(
                                        color: theme.colorScheme.primary,
                                        width: 1.4,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                    )
                                  : null,
                              child: Text(
                                '${entry.value}월',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: entry.value ==
                                          (_year == DateTime.now().year
                                              ? DateTime.now().month
                                              : _selected.month)
                                      ? FontWeight.w900
                                      : null,
                                  color: entry.value ==
                                          (_year == DateTime.now().year
                                              ? DateTime.now().month
                                              : _selected.month)
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  for (var row = 0; row < 7; row++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: gap),
                      child: Row(
                        children: [
                          SizedBox(
                            width: labelW,
                            child: Text(
                              row == 1
                                  ? '월'
                                  : row == 3
                                      ? '수'
                                      : row == 5
                                          ? '금'
                                          : '',
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          for (var col = 0; col < weeks; col++)
                            Builder(
                              builder: (_) {
                                final day = firstSunday.add(
                                  Duration(days: col * 7 + row),
                                );
                                if (day.year != _year) {
                                  return SizedBox(width: step, height: cell);
                                }
                                final n =
                                    counts['${day.month}-${day.day}'] ?? 0;
                                final favoriteN =
                                    favoriteCounts['${day.month}-${day.day}'] ??
                                        0;
                                final pastDay = _isPastDay(day);
                                final isToday = _sameDay(day, DateTime.now());
                                final isSelectedDay = _sameDay(day, _selected);
                                return Padding(
                                  padding: const EdgeInsets.only(right: gap),
                                  child: Tooltip(
                                    message:
                                        '${day.month}월 ${day.day}일 $label $n건'
                                        '${favoriteN > 0 ? ' · 즐겨찾기 $favoriteN건' : ''}',
                                    child: InkWell(
                                      onTap: () => _openDayModal(
                                        day,
                                        visibleEvents,
                                        initialType: type,
                                      ),
                                      child: Container(
                                        width: cell,
                                        height: cell,
                                        decoration: BoxDecoration(
                                          color: cellColor(n, past: pastDay),
                                          borderRadius:
                                              BorderRadius.circular(2),
                                          border: isSelectedDay
                                              ? Border.all(
                                                  color:
                                                      theme.colorScheme.primary,
                                                  width: 2.2,
                                                )
                                              : isToday
                                                  ? Border.all(
                                                      color: theme.colorScheme
                                                          .onSurface,
                                                      width: 1.2,
                                                    )
                                                  : n == 0
                                                      ? Border.all(
                                                          color: Colors
                                                              .grey.shade300,
                                                        )
                                                      : null,
                                        ),
                                        alignment: Alignment.center,
                                        child: favoriteN > 0
                                            ? Icon(
                                                Icons.star,
                                                size: cell,
                                                // 즐겨찾기 별은 지난 날짜여도
                                                // 노란색 마크로 구분한다.
                                                color: favoriteStarColor,
                                                shadows: const [
                                                  Shadow(
                                                    color: Color(0xFF5D4037),
                                                    blurRadius: 2,
                                                  ),
                                                ],
                                              )
                                            : null,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            );
            if (gridW <= c.maxWidth) return content;
            // 모바일처럼 표가 화면보다 넓으면, 올해는 이번 달,
            // 다른 해는 선택한 달이 보이도록 가로 스크롤을 맞춘다.
            // 연도/달/화면 너비가 바뀔 때만 이동하고, 사용자가 직접
            // 스크롤한 뒤의 재빌드에서는 위치를 되돌리지 않는다.
            final now = DateTime.now();
            final targetMonth = _year == now.year ? now.month : _selected.month;
            final targetCol = DateTime(_year, targetMonth, 1)
                    .difference(firstSunday)
                    .inDays ~/
                7;
            final ctrl = _grassScrollCtrls.putIfAbsent(
              type,
              () => ScrollController(),
            );
            final scrollKey = '$_year|$targetMonth|${c.maxWidth.round()}';
            if (_grassScrolledKey[type] != scrollKey) {
              _grassScrolledKey[type] = scrollKey;
              final maxOffset = gridW - c.maxWidth;
              final offset = (labelW + targetCol * step - c.maxWidth * 0.35)
                  .clamp(0.0, maxOffset);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || !ctrl.hasClients) return;
                if (_grassScrolledKey[type] != scrollKey) return;
                ctrl.jumpTo(offset.clamp(0.0, ctrl.position.maxScrollExtent));
              });
            }
            // 표가 화면보다 넓으면 스크롤바를 항상 보여 옆으로 넘겨 볼 수 있게 한다.
            return Scrollbar(
              controller: ctrl,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: ctrl,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(bottom: 12),
                child: content,
              ),
            );
          },
        ),
      ],
    );
  }

  /// 오늘 탭: 시작/마감/발표 내부 탭을 누르면 아래 목록이 그 종류로 바뀐다.
  Widget _todayList(List<PrizeEvent> visibleEvents) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final dayEvents = visibleEvents
        .where(
          (e) =>
              _sameDay(e.startDate, today) ||
              _sameDay(e.endDate, today) ||
              _sameDay(e.announceDate, today),
        )
        .toList()
      ..sort(compareByEnd);
    final theme = Theme.of(context);
    int countOf(String type) => switch (type) {
          'start' =>
            dayEvents.where((e) => _sameDay(e.startDate, today)).length,
          'end' => dayEvents.where((e) => _sameDay(e.endDate, today)).length,
          'announce' =>
            dayEvents.where((e) => _sameDay(e.announceDate, today)).length,
          _ => dayEvents.length,
        };
    bool matches(PrizeEvent e) => switch (_todayType) {
          'start' => _sameDay(e.startDate, today),
          'end' => _sameDay(e.endDate, today),
          'announce' => _sameDay(e.announceDate, today),
          _ => true,
        };
    final shown = dayEvents.where(matches).toList();
    const pageSize = 8;
    final pageCount = (shown.length / pageSize).ceil().clamp(1, 999);
    if (_todayPage >= pageCount) _todayPage = pageCount - 1;
    if (_todayPage < 0) _todayPage = 0;
    final pageEvents =
        shown.skip(_todayPage * pageSize).take(pageSize).toList();
    final tabs = <(String, String, Color)>[
      ('all', '전체', theme.colorScheme.primary),
      ('start', '시작', startColor),
      ('end', '마감', endColor),
      ('announce', '발표', announceColor),
    ];
    final selectedLabel = tabs.firstWhere((t) => t.$1 == _todayType).$2;

    Widget innerTab(String type, String label, Color color) {
      final n = countOf(type);
      final selected = _todayType == type;
      final compact = isCompactWidth(context);
      return Expanded(
        child: Tooltip(
          message: '오늘 $label $n건',
          child: InkWell(
            onTap: () => setState(() {
              _todayType = type;
              _todayPage = 0;
            }),
            borderRadius: BorderRadius.circular(10),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              height: compact ? 68 : 74,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              decoration: BoxDecoration(
                // 선택 칸은 종류 색으로 꽉 채우고 진한 테두리+체크로 강조한다.
                color: selected
                    ? color
                    : type == 'all'
                        ? theme.colorScheme.surfaceContainerHighest
                        : _grassColor(context, color, n),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected
                      ? theme.colorScheme.onSurface
                      : theme.colorScheme.outlineVariant,
                  width: selected ? 3 : 1,
                ),
                boxShadow: selected
                    ? [
                        BoxShadow(
                          color: color.withValues(alpha: 0.45),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (selected) ...[
                        const Icon(Icons.check_circle,
                            size: 16, color: Colors.white),
                        const SizedBox(width: 4),
                      ] else ...[
                        SquareDot(color: color, size: 9),
                      ],
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          label,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 13 : 14,
                            fontWeight:
                                selected ? FontWeight.w800 : FontWeight.w600,
                            color: selected ||
                                    (type != 'all' && n >= 3 && !selected)
                                ? Colors.white
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    selected
                        ? '${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')} · $n건'
                        : '$n건',
                    softWrap: false,
                    style: TextStyle(
                      fontSize: compact ? 10.5 : 11.5,
                      fontWeight: selected ? FontWeight.w800 : null,
                      color: selected || (type != 'all' && n >= 3 && !selected)
                          ? Colors.white
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (final (i, t) in tabs.indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              innerTab(t.$1, t.$2, t.$3),
            ],
          ],
        ),
        const SizedBox(height: 10),
        // 좁은 화면에서 제목·칩·안내가 한 줄을 넘으면 다음 줄로 넘긴다.
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: tabs
                    .firstWhere((t) => t.$1 == _todayType)
                    .$3
                    .withValues(alpha: 0.16),
                border: Border.all(
                  color: tabs.firstWhere((t) => t.$1 == _todayType).$3,
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_circle,
                    size: 16,
                    color: tabs.firstWhere((t) => t.$1 == _todayType).$3,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '$selectedLabel ${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')} · ${shown.length}건',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
            if (_favoritesOnly) _typeChip(const Color(0xFFF57F17), '즐겨찾기만'),
            Text(
              '행을 누르면 원본으로 이동',
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // 내부 탭(시작/마감/발표)은 모달을 열지 않고 아래 표만 그 종류로 바꾼다.
        if (shown.isEmpty)
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFFBFE6CF)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _modalListHeader(),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Text(
                      _favoritesOnly
                          ? '오늘 $selectedLabel 즐겨찾기 이벤트가 없습니다.'
                          : '오늘 $selectedLabel 이벤트가 없습니다.',
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFFBFE6CF)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _modalListHeader(),
                  for (final e in pageEvents)
                    _modalListRow(
                      today,
                      e,
                      (fn) => setState(fn),
                      highlightTypes:
                          _todayType == 'all' ? const {} : {_todayType},
                    ),
                ],
              ),
            ),
          ),
          if (pageCount > 1)
            _calendarPagingBar(pageCount, shown.length, _todayPage,
                (page) => setState(() => _todayPage = page)),
        ],
      ],
    );
  }

  /// 목록 페이징 바 (오늘 탭·날짜 모달 공통): 이전/페이지/다음 + 총 건수.
  /// 페이지가 많아도 한 줄을 넘지 않게 현재 페이지 주변만 보여준다.
  Widget _calendarPagingBar(
    int pageCount,
    int total,
    int page,
    void Function(int) onPage,
  ) {
    final theme = Theme.of(context);
    final pages = <int>{
      0,
      pageCount - 1,
      page - 1,
      page,
      page + 1,
    }.where((i) => i >= 0 && i < pageCount).toList()
      ..sort();
    Widget pageButton(int i) {
      final selected = i == page;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: selected
            ? FilledButton(
                onPressed: () {},
                style: FilledButton.styleFrom(
                  minimumSize: const Size(34, 34),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text('${i + 1}'),
              )
            : OutlinedButton(
                onPressed: () => onPage(i),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(34, 34),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text('${i + 1}'),
              ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      // 좁은 화면에서 페이지 버튼이 넘치면 가로 스크롤로 전부 볼 수 있게 한다.
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                tooltip: '이전 페이지',
                visualDensity: VisualDensity.compact,
                onPressed: page > 0 ? () => onPage(page - 1) : null,
              ),
              for (var idx = 0; idx < pages.length; idx++) ...[
                if (idx > 0 && pages[idx] > pages[idx - 1] + 1)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: Text('…'),
                  ),
                pageButton(pages[idx]),
              ],
              IconButton(
                icon: const Icon(Icons.chevron_right),
                tooltip: '다음 페이지',
                visualDensity: VisualDensity.compact,
                onPressed: page < pageCount - 1 ? () => onPage(page + 1) : null,
              ),
              const SizedBox(width: 6),
              Text(
                '${page + 1}/$pageCount 페이지 · 총 $total건',
                style: TextStyle(
                  fontSize: 12.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _favoritesButton() {
    // "즐겨찾기만" 토글은 로그인 상태에서만 표시한다.
    if (!widget.isLoggedIn) return const SizedBox.shrink();
    // Search/레이더와 같은 "즐겨찾기만" 토글
    if (_favoritesOnly) {
      return FilledButton.icon(
        onPressed: () => setState(() {
          _favoritesOnly = false;
          _todayPage = 0;
        }),
        style: FilledButton.styleFrom(
          backgroundColor: Colors.black,
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          visualDensity: VisualDensity.compact,
        ),
        icon: const Icon(Icons.star, size: 15),
        label: const Text('즐겨찾기만'),
      );
    }
    return OutlinedButton.icon(
      onPressed: () {
        if (!widget.isLoggedIn) {
          widget.onLogin();
          return;
        }
        setState(() {
          _favoritesOnly = true;
          _todayPage = 0;
        });
      },
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        visualDensity: VisualDensity.compact,
      ),
      icon: const Icon(Icons.star_border, size: 15),
      label: const Text('즐겨찾기만'),
    );
  }

  Widget _dayCell(
    BuildContext context,
    DateTime? day,
    Map<String, List<(PrizeEvent, Color)>> entriesByDay,
    List<PrizeEvent> visibleEvents,
    double cellW,
    double cellH,
  ) {
    if (day == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final entries = entriesByDay['${day.year}-${day.month}-${day.day}'] ??
        const <(PrizeEvent, Color)>[];
    final isSelected = _sameDay(day, _selected);
    final isToday = _sameDay(day, DateTime.now());
    final pastDay = _isPastDay(day); // 지난 날짜는 회색으로 표시
    final dimmed = _weekly && day.month != _selected.month;
    final weekendColor = day.weekday == DateTime.sunday
        ? endColor
        : day.weekday == DateTime.saturday
            ? announceColor
            : null;
    // 잔디 형태: 시작/마감/발표 세 줄의 색 농도로 건수를 보여준다.
    int countOf(Color c) => entries.where((e) => e.$2 == c).length;
    bool hasFavoriteOf(Color c) => entries.any(
          (e) => e.$2 == c && widget.favoriteIds.contains(e.$1.id),
        );
    final counts = <(String, Color, int, bool)>[
      ('시작', startColor, countOf(startColor), hasFavoriteOf(startColor)),
      ('마감', endColor, countOf(endColor), hasFavoriteOf(endColor)),
      (
        '발표',
        announceColor,
        countOf(announceColor),
        hasFavoriteOf(announceColor)
      ),
    ];
    final stripH = _weekly ? 15.0 : 11.0;
    return Padding(
      padding: const EdgeInsets.all(2),
      child: InkWell(
        onTap: () => _openDayModal(day, visibleEvents),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          decoration: BoxDecoration(
            color: isSelected
                ? theme.colorScheme.primaryContainer
                : isToday
                    ? theme.colorScheme.surfaceContainerHighest
                    : null,
            borderRadius: BorderRadius.circular(10),
            border: isSelected
                ? Border.all(color: theme.colorScheme.primary, width: 3)
                : isToday
                    ? Border.all(color: theme.colorScheme.primary)
                    : null,
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: theme.colorScheme.primary.withValues(alpha: 0.35),
                      blurRadius: 7,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          padding:
              EdgeInsets.fromLTRB(cellW < 58 ? 3 : 5, 4, cellW < 58 ? 3 : 5, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '${day.day}',
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.15,
                      color: pastDay
                          ? expiredColor
                          : dimmed
                              ? theme.colorScheme.onSurfaceVariant.withValues(
                                  alpha: 0.45,
                                )
                              : weekendColor,
                      fontWeight: (isToday || isSelected)
                          ? FontWeight.bold
                          : FontWeight.normal,
                    ),
                  ),
                  if (isSelected) ...[
                    const Spacer(),
                    Icon(
                      Icons.check_circle,
                      size: 15,
                      color: theme.colorScheme.primary,
                    ),
                  ],
                ],
              ),
              const Spacer(),
              for (final (label, color, n, hasFavorite) in counts) ...[
                Tooltip(
                  message:
                      '${day.month}월 ${day.day}일 $label $n건${hasFavorite ? ' · 즐겨찾기 있음' : ''}',
                  child: Container(
                    height: stripH,
                    decoration: BoxDecoration(
                      color: dimmed
                          ? _grassColor(context, color, n, past: pastDay)
                              .withValues(alpha: 0.45)
                          : _grassColor(context, color, n, past: pastDay),
                      borderRadius: BorderRadius.circular(2),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Row(
                      children: [
                        if (hasFavorite)
                          Icon(
                            Icons.star,
                            size: stripH - 2,
                            color: favoriteStarColor,
                            shadows: const [
                              Shadow(
                                  color: Color(0xFF5D4037), blurRadius: 2),
                            ],
                          ),
                        const Spacer(),
                        if (n > 0)
                          Text(
                            '$n',
                            style: TextStyle(
                              fontSize: 9.5,
                              height: 1,
                              fontWeight: FontWeight.w700,
                              color: n >= 3
                                  ? Colors.white
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 2),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 날짜를 누르면 그날 이벤트를 표 형태 모달로 띄운다.
  /// 오른쪽 위 X 버튼과 바깥 영역 탭으로 닫을 수 있다.
  void _openDayModal(DateTime day, List<PrizeEvent> visibleEvents,
      {String? initialType}) {
    setState(() => _selected = day);
    final dayEvents = visibleEvents
        .where(
          (e) =>
              _sameDay(e.startDate, day) ||
              _sameDay(e.endDate, day) ||
              _sameDay(e.announceDate, day),
        )
        .toList()
      ..sort(compareByEnd); // 마감 임박순 (즐겨찾기 우선 배치 없음)
    // 모달 안에서 시작/발표/마감 종류로 걸러 볼 수 있게 한다 (빈 집합 = 전체).
    final typeFilter = <String>{if (initialType != null) initialType};
    final modalPage = [0]; // 모달 페이징 현재 페이지 (0부터)
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) {
        final size = MediaQuery.sizeOf(dialogContext);
        final wide = size.width >= 900;
        return Dialog(
          insetPadding: EdgeInsets.symmetric(
            horizontal: wide ? 32 : 12,
            vertical: wide ? 28 : 16,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 880,
              maxHeight: size.height * 0.88,
            ),
            child: StatefulBuilder(
              builder: (context, setModalState) => _dayModalContent(context,
                  day, dayEvents, setModalState, typeFilter, modalPage),
            ),
          ),
        );
      },
    );
  }

  Widget _dayModalContent(
    BuildContext context,
    DateTime day,
    List<PrizeEvent> dayEvents,
    StateSetter setModalState,
    Set<String> typeFilter,
    List<int> modalPage,
  ) {
    final theme = Theme.of(context);
    const weekdays = ['월', '화', '수', '목', '금', '토', '일'];
    final startCount =
        dayEvents.where((e) => _sameDay(e.startDate, day)).length;
    final endCount = dayEvents.where((e) => _sameDay(e.endDate, day)).length;
    final announceCount =
        dayEvents.where((e) => _sameDay(e.announceDate, day)).length;
    bool matchesType(PrizeEvent e) =>
        typeFilter.isEmpty ||
        (typeFilter.contains('start') && _sameDay(e.startDate, day)) ||
        (typeFilter.contains('end') && _sameDay(e.endDate, day)) ||
        (typeFilter.contains('announce') && _sameDay(e.announceDate, day));
    final shownEvents = dayEvents.where(matchesType).toList();
    // 모바일/짧은 화면에서는 페이지당 5개로 줄여 모달 안에서
    // 스크롤에 기대지 않고 페이징으로 넘겨 보게 한다. 넓은 화면은 기존 8개.
    final pageSize =
        (isCompactWidth(context) || MediaQuery.sizeOf(context).height < 760)
            ? 5
            : 8;
    final pageCount = (shownEvents.length / pageSize).ceil().clamp(1, 999);
    if (modalPage[0] >= pageCount) modalPage[0] = pageCount - 1;
    if (modalPage[0] < 0) modalPage[0] = 0;
    final pageEvents =
        shownEvents.skip(modalPage[0] * pageSize).take(pageSize).toList();
    Widget filterChip(String key, Color color, String label, int count) {
      final selected = typeFilter.contains(key);
      return FilterChip(
        selected: selected,
        showCheckmark: true,
        checkmarkColor: Colors.white,
        selectedColor: color,
        backgroundColor: color.withValues(alpha: 0.12),
        side: BorderSide(color: color, width: selected ? 2.4 : 1),
        avatar: SquareDot(color: selected ? Colors.white : color, size: 9),
        label: Text(
          '$label $count건',
          softWrap: false,
          style: TextStyle(
            color: selected ? Colors.white : null,
            fontWeight: selected ? FontWeight.w900 : FontWeight.w600,
          ),
        ),
        visualDensity: VisualDensity.compact,
        onSelected: count == 0
            ? null
            : (v) => setModalState(() {
                  modalPage[0] = 0;
                  if (v) {
                    typeFilter.add(key);
                  } else {
                    typeFilter.remove(key);
                  }
                }),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 6, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${day.year}년 ${day.month}월 ${day.day}일 (${weekdays[day.weekday - 1]})',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                dayEvents.isEmpty
                    ? '이벤트 없음'
                    : typeFilter.isEmpty
                        ? '${dayEvents.length}건'
                        : '${shownEvents.length}/${dayEvents.length}건',
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 13,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: '닫기',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
        if (dayEvents.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  label: Text(
                    '전체 ${dayEvents.length}건',
                    softWrap: false,
                    style: TextStyle(
                      color: typeFilter.isEmpty ? Colors.white : null,
                      fontWeight: typeFilter.isEmpty
                          ? FontWeight.w900
                          : FontWeight.w600,
                    ),
                  ),
                  selected: typeFilter.isEmpty,
                  showCheckmark: true,
                  checkmarkColor: Colors.white,
                  selectedColor: theme.colorScheme.primary,
                  side: BorderSide(
                    color: theme.colorScheme.primary,
                    width: typeFilter.isEmpty ? 2.4 : 1,
                  ),
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setModalState(() {
                    modalPage[0] = 0;
                    typeFilter.clear();
                  }),
                ),
                filterChip('start', startColor, '시작', startCount),
                filterChip('end', endColor, '마감', endCount),
                filterChip('announce', announceColor, '발표', announceCount),
                if (_favoritesOnly) _typeChip(const Color(0xFFF57F17), '즐겨찾기만'),
              ],
            ),
          ),
        if (isCompactWidth(context) && dayEvents.isNotEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: DateLegend(compact: true),
          ),
        const Divider(height: 1),
        Flexible(
          child: shownEvents.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 36),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.event_busy,
                        size: 36,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        typeFilter.isNotEmpty
                            ? '선택한 종류의 이벤트가 없습니다.'
                            : _favoritesOnly
                                ? '이 날짜에는 즐겨찾기 이벤트가 없습니다.'
                                : '이 날짜에는 시작/마감/발표 이벤트가 없습니다.',
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 세로가 짧으면 목록만 스크롤되고 페이징 바는 아래에 남는다.
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: const Color(0xFFBFE6CF),
                              ),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _modalListHeader(),
                                Flexible(
                                  child: ListView.builder(
                                    shrinkWrap: true,
                                    itemCount: pageEvents.length,
                                    itemBuilder: (_, i) => _modalListRow(
                                      day,
                                      pageEvents[i],
                                      setModalState,
                                      highlightTypes: typeFilter,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (pageCount > 1)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                        child: _calendarPagingBar(
                          pageCount,
                          shownEvents.length,
                          modalPage[0],
                          (page) => setModalState(() => modalPage[0] = page),
                        ),
                      )
                    else
                      const SizedBox(height: 12),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _modalListHeader() {
    final compact = isCompactWidth(context);
    Widget cell(String label, int flex) => Expanded(
          flex: flex,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: const BoxDecoration(
              border: Border(right: BorderSide(color: Color(0xFFBFE6CF))),
            ),
            child: Text(
              label,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ),
        );
    return Container(
      decoration: const BoxDecoration(
        color: headerGreen,
        border: Border(bottom: BorderSide(color: Color(0xFFBFE6CF))),
      ),
      child: Row(
        children: [
          SizedBox(
            width: compact ? 40 : 46,
            child: const Icon(Icons.star, size: 17, color: favoriteStarColor),
          ),
          cell(compact ? '경품/이벤트' : '경품명 / 이벤트명', 6),
          cell('기간', 3),
        ],
      ),
    );
  }

  Widget _modalListRow(
    DateTime day,
    PrizeEvent e,
    StateSetter setModalState, {
    Set<String> highlightTypes = const {},
  }) {
    final isFav = widget.favoriteIds.contains(e.id);
    final expired = isExpiredEvent(e, widget.feedIds);
    // 기간이 남은 이벤트는 모달 날짜가 지났어도 행을 회색으로 만들지 않는다.
    // 지난 날짜 줄만 PeriodLines에서 회색으로 표시한다.
    final pastDay = expired;
    final name = prizeLabel(e);
    final sub = e.displayName != name ? e.displayName : e.category;
    return Container(
      decoration: BoxDecoration(
        color: pastDay ? Colors.grey.shade100 : Colors.white,
        border: const Border(
          bottom: BorderSide(color: Color(0xFFE3E3E6)),
        ),
      ),
      child: InkWell(
        onTap: () => openEventLink(context, e),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: isCompactWidth(context) ? 40 : 46,
                child: Container(
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    border: Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                  ),
                  child: IconButton(
                    icon: Icon(
                      isFav ? Icons.star : Icons.star_border,
                      color: isFav ? favoriteStarColor : Colors.grey,
                    ),
                    tooltip: isFav ? '즐겨찾기 삭제' : '즐겨찾기 추가',
                    onPressed: () {
                      widget.onToggleFavorite(e);
                      setModalState(() {});
                    },
                  ),
                ),
              ),
              Expanded(
                flex: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: const BoxDecoration(
                    border: Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // 그날 시작/마감/발표가 겹치는 이벤트만 구분 배지를 남긴다.
                      // 하나만 해당하면 요약 칩과 기간 표시로 충분해 중복 배지를 뺀다.
                      if ([
                                _sameDay(e.startDate, day),
                                _sameDay(e.endDate, day),
                                _sameDay(e.announceDate, day),
                              ].where((v) => v).length >
                              1 ||
                          e.hasMissingDate) ...[
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if ([
                                  _sameDay(e.startDate, day),
                                  _sameDay(e.endDate, day),
                                  _sameDay(e.announceDate, day),
                                ].where((v) => v).length >
                                1) ...[
                              if (_sameDay(e.startDate, day))
                                _typeChip(
                                    pastDay ? expiredColor : startColor, '시작'),
                              if (_sameDay(e.endDate, day))
                                _typeChip(
                                    pastDay ? expiredColor : endColor, '마감'),
                              if (_sameDay(e.announceDate, day))
                                _typeChip(
                                    pastDay ? expiredColor : announceColor,
                                    '발표'),
                            ],
                            // 일부 날짜만 있는 항목은 누락 종류를 배지로 구분한다.
                            if (e.hasMissingDate)
                              _typeChip(
                                expired
                                    ? expiredColor
                                    : const Color(0xFF757575),
                                '${e.missingDateText} · ${e.missingDateLabels.join('·')} 누락',
                              ),
                          ],
                        ),
                        const SizedBox(height: 5),
                      ],
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: isCompactWidth(context) ? 14 : 15,
                                height: 1.3,
                                fontWeight: FontWeight.w600,
                                color: pastDay ? Colors.grey.shade500 : null,
                                decoration:
                                    expired ? TextDecoration.lineThrough : null,
                              ),
                            ),
                          ),
                          if (expired) ...[
                            const SizedBox(width: 6),
                            const ExpiredBadge(),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        sub,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.3,
                          color: Colors.grey.shade600,
                          decoration:
                              expired ? TextDecoration.lineThrough : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: PeriodLines(
                    event: e,
                    dimmed: expired,
                    highlightLabels: {
                      if (highlightTypes.contains('start')) '시작',
                      if (highlightTypes.contains('end')) '마감',
                      if (highlightTypes.contains('announce')) '발표',
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _typeChip(Color c, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        border: Border.all(color: c.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SquareDot(color: c, size: 8),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: c,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// 1) 레이더 뷰 (메인): 화면 전체를 꽉 채우는 각진 직사각형 패널 + 동심 사각형 링
//    필터는 왼쪽 범례 토글(전체·오늘 영역·시작/마감/발표 종류별 날짜 있음/추적/확인 필요)로
//    거르고, 지난 이벤트는 레이더에 표시하지 않는다. 탐지 범위 기본값은
//    7일이며, 핀치/휠/패널 버튼으로 확대·이동할 수 있다.
//    스캐너 회전 애니메이션, 사각형 점 3색 마커 (레이블 텍스트 없음, 상세는 점 탭)
// ─────────────────────────────────────────────────────────────
/// 레이더 카테고리 구역: 표시 중인 건수에 비례해 너비를 나눠 배치한다.
const radarCategories = [
  'PC/IT',
  '가전·디지털',
  '생활·식품',
  '여행·숙박',
  '자동차·모빌리티',
  '문화·티켓',
  '뷰티·패션',
  '기타',
];

int radarCategoryIndex(String category) {
  final i = radarCategories.indexOf(category);
  return i < 0 ? radarCategories.length - 1 : i;
}

/// 카테고리 구역 중심 각도 (위쪽부터 시계 방향).
double radarCategoryAngle(String category) =>
    -math.pi / 2 + radarCategoryIndex(category) * math.pi / 4;

/// 레이더 의미 군집: 카테고리 구역 대신 search_tags·경품명·이벤트명이
/// 비슷한 항목끼리 근처에 배치한다. 결정적이라 새로고침해도 같은 자리다.
class RadarCluster {
  const RadarCluster(this.index, this.start, this.end, this.eventIds);
  final int index;
  final double start;
  final double end;
  final List<String> eventIds;
  double get center => (start + end) / 2;
  double get width => end - start;
  int get count => eventIds.length;
}

Set<String> _radarTokens(PrizeEvent e) {
  const stop = {
    '이벤트', '경품', '응모', '추첨', '증정', '행사', '진행', '당첨', '선물',
    '2026', '12월', '연말', '크리스마스', '룰렛', '퀴즈',
  };
  final tokens = <String>{};
  void add(String? text, {bool whole = false}) {
    if (text == null) return;
    final norm = text.toLowerCase().trim();
    if (whole && norm.length >= 2) tokens.add(norm);
    for (final w in norm.split(RegExp(r'[^0-9a-z가-힣]+'))) {
      if (w.length >= 2 && !stop.contains(w)) tokens.add(w);
    }
  }

  for (final t in e.searchTags) {
    add(t, whole: true);
  }
  add(e.prizeName, whole: true);
  add(e.displayName);
  return tokens;
}

/// 이벤트 목록 → (군집 목록, 이벤트 id → 군집, 이벤트 id → 군집 안 순위 0~1)
(List<RadarCluster>, Map<String, RadarCluster>, Map<String, double>)
    radarClusters(List<PrizeEvent> events) {
  final sorted = [...events]
    ..sort((a, b) {
      final byPrize = (a.prizeName ?? a.title).compareTo(b.prizeName ?? b.title);
      return byPrize != 0 ? byPrize : a.id.compareTo(b.id);
    });
  final groups = <List<PrizeEvent>>[];
  final groupTokens = <Set<String>>[];
  for (final e in sorted) {
    final tokens = _radarTokens(e);
    var best = -1;
    var bestScore = 0.0;
    for (var i = 0; i < groups.length; i++) {
      if (tokens.isEmpty || groupTokens[i].isEmpty) continue;
      final overlap = tokens.intersection(groupTokens[i]).length;
      if (overlap == 0) continue;
      final score =
          overlap / math.min(tokens.length, groupTokens[i].length);
      if (score > bestScore) {
        bestScore = score;
        best = i;
      }
    }
    if (best >= 0 && bestScore >= 0.25) {
      groups[best].add(e);
      groupTokens[best].addAll(tokens);
    } else {
      groups.add([e]);
      groupTokens.add({...tokens});
    }
  }
  // 큰 군집부터, 같으면 첫 이벤트 제목순으로 각도를 나눈다.
  final order = List.generate(groups.length, (i) => i)
    ..sort((a, b) {
      final bySize = groups[b].length.compareTo(groups[a].length);
      if (bySize != 0) return bySize;
      return groups[a].first.title.compareTo(groups[b].first.title);
    });
  final weights = [
    for (final i in order) 0.55 + math.sqrt(groups[i].length.toDouble()),
  ];
  final total = weights.fold<double>(0, (a, b) => a + b);
  var angle = -math.pi / 2;
  final clusters = <RadarCluster>[];
  final byEvent = <String, RadarCluster>{};
  final rankByEvent = <String, double>{};
  for (var k = 0; k < order.length; k++) {
    final group = [...groups[order[k]]]
      ..sort((a, b) {
        final byTitle = a.title.compareTo(b.title);
        return byTitle != 0 ? byTitle : a.id.compareTo(b.id);
      });
    final width = total == 0 ? 0.0 : weights[k] / total * 2 * math.pi;
    final cluster = RadarCluster(
      k,
      angle,
      angle + width,
      [for (final e in group) e.id],
    );
    clusters.add(cluster);
    for (var i = 0; i < group.length; i++) {
      byEvent[group[i].id] = cluster;
      rankByEvent[group[i].id] =
          group.length == 1 ? 0.5 : i / (group.length - 1);
    }
    angle += width;
  }
  return (clusters, byEvent, rankByEvent);
}

enum _RadarKind { start, end, announce }

/// 날짜 종류 필터 공용 (레이더·즐겨찾기): 라벨·색·이벤트 날짜
extension _RadarKindX on _RadarKind {
  String get label => switch (this) {
        _RadarKind.start => '시작일',
        _RadarKind.end => '마감일',
        _RadarKind.announce => '발표일',
      };

  String get shortLabel => switch (this) {
        _RadarKind.start => '시작',
        _RadarKind.end => '마감',
        _RadarKind.announce => '발표',
      };

  Color get color => switch (this) {
        _RadarKind.start => startColor,
        _RadarKind.end => endColor,
        _RadarKind.announce => announceColor,
      };

  DateTime? dateOf(PrizeEvent e) => switch (this) {
        _RadarKind.start => e.startDate,
        _RadarKind.end => e.endDate,
        _RadarKind.announce => e.announceDate,
      };
}

/// 레이더 날짜 범위 필터: 오늘(오늘만)·내일(내일까지)·이번주(7일 이내)·
/// 한달(한달 이내)·한달↑(한달 이상). 기본값은 일주일.
enum _RadarRange {
  today('오늘'),
  day1('내일'),
  week('일주일'),
  month('한달'),
  overMonth('한달↑');

  const _RadarRange(this.label);
  final String label;

  /// 상태 문구용 설명 (레이블과 실제 동작 일치).
  String get description => switch (this) {
        _RadarRange.today => '오늘',
        _RadarRange.day1 => '내일까지',
        _RadarRange.week => '일주일(7일 이내)',
        _RadarRange.month => '한달 이내',
        _RadarRange.overMonth => '한달 이상',
      };

  /// 범위별 링 (비율, 라벨). 구간 배치(bandFor)와 같은 경계를 쓴다.
  List<(double, String)> get rings => switch (this) {
        _RadarRange.today => const [(0.95, '오늘')],
        _RadarRange.day1 => const [(0.55, '오늘'), (0.95, '내일')],
        _RadarRange.week => const [
            (0.34, '내일'),
            (0.72, '일주일'),
          ],
        _RadarRange.month => const [
            (0.45, '일주일'),
            (0.95, '한달'),
          ],
        // 한달 넘는 건 더 나누지 않고 한달↑ 하나로 묶는다.
        _RadarRange.overMonth => const [(0.95, '한달↑')],
      };

  /// 남은 일수가 속한 날짜 링 구간.
  ///
  /// 반환값은 (구간 번호, 안쪽 비율, 바깥쪽 비율, 구간 안 날짜 위치 0~1)이다.
  /// 점은 정확한 날짜 위치 한 줄에만 놓지 않고, 이 구간 전체 면적에
  /// 골고루 퍼지도록 배치한다. 날짜 위치는 구간 안에서 바깥쪽일수록
  /// 날짜가 먼 경향을 약하게 남기는 데만 쓴다.
  (int, double, double, double) bandFor(int? days) {
    if (days == null) {
      // 날짜 없는 항목은 한달↑ 구간에 [?]/[!]로 표시한다.
      return (0, 0.28, 0.95, 0.5);
    }
    // 오늘(D-0)은 중심 쪽 사각형 오늘 영역 안에 따로 찍는다.
    // 오늘 범위에서는 오늘 영역을 넓게 써서 마커가 겹치지 않게 한다.
    if (days == 0) {
      return this == _RadarRange.today
          ? (99, 0.06, 0.90, 0.5)
          : (99, 0.06, 0.26, 0.5);
    }
    return switch (this) {
      _RadarRange.today => (99, 0.06, 0.90, 0.5),
      _RadarRange.day1 => (0, 0.34, 0.95, 0.5),
      _RadarRange.week => days <= 1
          ? (0, 0.28, 0.34, 0.5)
          : days <= 3
              ? (1, 0.34, 0.52, (days - 2 + 0.5) / 2)
              : days <= 5
                  ? (2, 0.52, 0.72, (days - 4 + 0.5) / 2)
                  : (3, 0.72, 0.95, (days - 6 + 0.5) / 2),
      _RadarRange.month => days <= 7
          ? (0, 0.28, 0.38, days / 8)
          : days <= 15
              ? (1, 0.38, 0.58, (days - 8 + 0.5) / 8)
              : (2, 0.58, 0.95, (days - 16 + 0.5) / 15),
      // 한달↑는 구간을 더 나누지 않는다.
      _RadarRange.overMonth =>
        (0, 0.28, 0.95, math.min((days - 31) / 90, 1.0)),
    };
  }

  bool includes(int? days) => switch (this) {
        _RadarRange.today => days == 0,
        _RadarRange.day1 => days != null && days <= 1,
        _RadarRange.week => days != null && days <= 7,
        _RadarRange.month => days != null && days <= 30,
        // 한달↑: 한달(30일) 초과 날짜와 날짜 없는 항목([?]/[!])
        _RadarRange.overMonth => days == null || days > 30,
      };
}

class _RadarMarker {
  const _RadarMarker({
    required this.event,
    required this.kind,
    required this.daysLeft,
    required this.angle,
    required this.fraction,
    required this.x,
    required this.y,
  });

  final PrizeEvent event;
  final _RadarKind? kind; // null이면 날짜 없음 ([?]/[!] 마커)
  final int? daysLeft;
  final double angle; // 라디안 (정규화 좌표 기준)
  final double fraction; // 중심에서 사각형 경계까지의 비율 0~1
  final double x; // 정규화 좌표 -1~1 (직사각형 패널에 맞춰 가로로 늘어난다)
  final double y; // 정규화 좌표 -1~1

  Color get color => (daysLeft ?? 0) < 0
      ? const Color(0xFF9E9E9E) // 지난 시작일은 회색 마커
      : switch (kind) {
          _RadarKind.start => startColor,
          _RadarKind.end => endColor,
          _RadarKind.announce => announceColor,
          // 날짜 없음: 추적중은 초록 칸에 흰 ?, 직접 확인 필요는 빨강 칸에 흰 !
          null => event.missingDateSymbol == '!' ? endColor : startColor,
        };

  String get kindLabel => switch (kind) {
        _RadarKind.start => '시작일',
        _RadarKind.end => '마감일',
        _RadarKind.announce => '발표일',
        null => event.missingDateText,
      };

  /// 점이 찍히는 직사각형 영역 안에서의 위치.
  /// 패널이 가로로 길면 x가, 세로로 길면 y가 그만큼 늘어나 화면을 채운다.
  Offset position(Rect plotRect) =>
      plotRect.center + Offset(x * plotRect.width / 2, y * plotRect.height / 2);
}

class _RadarCandidate {
  const _RadarCandidate({
    required this.event,
    required this.kind,
    required this.daysLeft,
    required this.band,
    required this.inner,
    required this.outer,
    required this.dateUnit,
    required this.originalIndex,
  });

  final PrizeEvent event;
  final _RadarKind? kind;
  final int? daysLeft;
  final int band;
  final double inner;
  final double outer;
  final double dateUnit;
  final int originalIndex;

  /// 같은 이벤트의 종류별 마커를 구분하는 키.
  String get key => '${event.id}:${kind?.name ?? 'none'}';
}

class _RadarPlacement {
  _RadarPlacement({
    required this.candidate,
    required this.x,
    required this.y,
    required this.minDistance,
    this.sectorStart,
    this.sectorEnd,
  });

  final _RadarCandidate candidate;
  double x;
  double y;
  final double minDistance;
  final double? sectorStart;
  final double? sectorEnd;

  double get innerLimit => candidate.inner + 0.018;
  double get outerLimit => candidate.outer - 0.018;

  void clampToBand() {
    final radius = math.max(x.abs(), y.abs());
    if (radius < 0.0001) {
      x = innerLimit;
      y = 0;
      return;
    }
    if (radius < innerLimit) {
      final scale = innerLimit / radius;
      x *= scale;
      y *= scale;
    } else if (radius > outerLimit) {
      final scale = outerLimit / radius;
      x *= scale;
      y *= scale;
    }
    // 반발 보정으로 의미 군집을 벗어나지 않게 각도를 군집 안에 묶는다.
    if (sectorStart != null && sectorEnd != null) {
      final r = math.max(x.abs(), y.abs());
      if (r < 0.0001) return;
      var angle = math.atan2(y, x);
      // 구역 각도 범위(-pi/2 ~ 3pi/2)에 맞춰 정규화한다.
      while (angle < sectorStart! - math.pi) {
        angle += 2 * math.pi;
      }
      while (angle > sectorEnd! + math.pi) {
        angle -= 2 * math.pi;
      }
      final inset = math.min(0.03, (sectorEnd! - sectorStart!) * 0.08);
      final clamped =
          angle.clamp(sectorStart! + inset, sectorEnd! - inset).toDouble();
      if (clamped != angle) {
        final dx = math.cos(clamped);
        final dy = math.sin(clamped);
        final scale = r / math.max(dx.abs(), dy.abs());
        x = dx * scale;
        y = dy * scale;
      }
    }
  }
}

List<_RadarMarker> buildRadarMarkers(
  List<PrizeEvent> events,
  Set<_RadarRange> ranges, {
  Set<_RadarKind> kindFilters = const {}, // 비어 있으면 전체, 복수 선택 가능
  Set<String> favoriteIds = const {},
  String? missingSymbolFilter, // '?' 추적중 / '!' 직접 확인 필요만 보기
  _RadarKind? missingKindFilter, // 누락 날짜 종류(시작/마감/발표)
  double aspect = 1, // 마커 영역 가로/세로 비율 (직사각형 패널 간격 보정용)
}) {
  // 화면에서 실제로 벌어지는 만큼 간격을 재도록 좌표 축을 늘려서 본다.
  // 복수 선택한 날짜 구간의 합집합을 표시하고, 링 배치는 가장 넓은
  // 구간 기준으로 한다.
  final range = ranges.reduce((a, b) => a.index > b.index ? a : b);
  bool includesDays(int? days) => ranges.any((r) => r.includes(days));
  final scaleX = math.max(1.0, aspect);
  final scaleY = math.max(1.0, 1 / aspect);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final candidates = <_RadarCandidate>[];

  // 점 하나 = 이벤트 하나. 시작/마감/발표 중 가장 가까운 다가오는 날짜가
  // 속한 링 구간과 색을 정하고, 스캔 강조도 이벤트 단위로 일어난다.
  for (var index = 0; index < events.length; index++) {
    final e = events[index];
    // 날짜 종류 필터가 있으면 그 날짜 기준으로만 점을 찍는다.
    final dates = <(_RadarKind, DateTime?)>[
      for (final k in _RadarKind.values)
        if (kindFilters.isEmpty || kindFilters.contains(k)) (k, k.dateOf(e)),
    ];
    _RadarKind? bestKind;
    int? bestDays;
    for (final (kind, date) in dates) {
      if (date == null) continue;
      final days = DateTime(
        date.year,
        date.month,
        date.day,
      ).difference(today).inDays;
      if (days < 0) continue; // 지난 날짜는 레이더에 표시하지 않는다
      if (bestDays == null || days < bestDays) {
        bestKind = kind;
        bestDays = days;
      }
    }
    // 시작·마감·발표가 전부 지난 이벤트는 레이더에 표시하지 않는다.
    // (마감은 지났지만 발표가 남은 경우처럼 남은 날짜가 있으면 그 날짜로 표시)
    final allDates =
        [e.startDate, e.endDate, e.announceDate].whereType<DateTime>().toList();
    if (allDates.isNotEmpty &&
        allDates
            .every((d) => DateTime(d.year, d.month, d.day).isBefore(today))) {
      continue;
    }
    // 종류별 누락 필터: 그 종류 날짜가 없고 상태 기호가 맞는 항목만 남긴다.
    if (missingSymbolFilter != null) {
      if (e.missingDateSymbol != missingSymbolFilter) continue;
      if (missingKindFilter != null && missingKindFilter.dateOf(e) != null) {
        continue;
      }
      // 다른 날짜가 있으면 그 날짜 위치에 찍는다. 날짜가 하나도 없으면
      // 한달↑ 구간을 선택했을 때만 바깥 구간에 찍는다.
      if (e.hasAnyDate) {
        if (bestDays == null) continue;
        if (!includesDays(bestDays)) continue;
      } else if (!includesDays(null)) {
        continue;
      }
    } else if (!e.hasAnyDate) {
      // 날짜가 하나도 없는 항목은 오늘/내일/이번주/한달 구간에 넣지
      // 않는다. 한달↑를 선택했을 때만 [?]/[!] 마커로 바깥 구간에 표시한다.
      if (kindFilters.isNotEmpty) continue;
      if (!includesDays(null)) continue;
    } else {
      if (bestDays == null) continue;
      if (!includesDays(bestDays)) continue;
    }
    // 전체 필터에서는 같은 이벤트의 시작·마감·발표 마커를 각각 찍어
    // 점선으로 잇는다. 종류/누락 필터에서는 마커 하나만 찍는다.
    final groupMode = missingSymbolFilter == null && kindFilters.length != 1;
    if (groupMode && e.hasAnyDate) {
      for (final (kind, date) in dates) {
        if (date == null) continue;
        final days =
            DateTime(date.year, date.month, date.day).difference(today).inDays;
        // 이미 시작된 이벤트는 지난 시작일을 회색 마커로 함께 찍어
        // 시작-마감-발표 연결이 보이게 한다(전부 지난 이벤트는 위에서 제외).
        final isPastStart = kind == _RadarKind.start && days < 0;
        if (!isPastStart && (days < 0 || !includesDays(days))) continue;
        final (band, inner, outer, dateUnit) =
            range.bandFor(isPastStart ? bestDays : days);
        candidates.add(
          _RadarCandidate(
            event: e,
            kind: kind,
            daysLeft: days,
            band: band,
            inner: inner,
            outer: outer,
            dateUnit: dateUnit,
            originalIndex: index,
          ),
        );
      }
      continue;
    }
    final (band, inner, outer, dateUnit) = range.bandFor(bestDays);
    candidates.add(
      _RadarCandidate(
        event: e,
        kind: bestKind,
        daysLeft: bestDays,
        band: band,
        inner: inner,
        outer: outer,
        dateUnit: dateUnit,
        originalIndex: index,
      ),
    );
  }
  final groupMode = missingSymbolFilter == null && kindFilters.length != 1;

  // 같은 날짜 구간 안에서는 중심 근처 한 줄에 몰지 않고 구간 전체 면적에
  // 퍼뜨린다. 각도는 황금각 순서로, 반경은 해시 순위의 면적 분위수로 정해
  // guid 기준 결정성을 유지하면서 구간을 고르게 채운다.
  // 데이터 기반 배치: 카테고리 구역 안에서 남은 기간이 짧은 순,
  // 같으면 제목순으로 각도를 고르게 나눈다. 해시/랜덤 산포는 쓰지 않아
  // 같은 데이터면 새로고침해도 같은 위치에 찍힌다.
  // 의미 군집 배치: 비슷한 항목끼리 같은 각도 구간에 모으고,
  // 중심에서의 거리는 남은 기간이 정한다.
  final uniqueEvents = <String, PrizeEvent>{};
  for (final c in candidates) {
    uniqueEvents[c.event.id] = c.event;
  }
  final (_, clusterByEvent, categoryRank) =
      radarClusters(uniqueEvents.values.toList());

  final byBand = <int, List<_RadarCandidate>>{};
  for (final candidate in candidates) {
    byBand.putIfAbsent(candidate.band, () => []).add(candidate);
  }

  final placements = <_RadarPlacement>[];
  for (final entry in byBand.entries) {
    final bandCandidates = [...entry.value]..sort((a, b) {
        final byDays = (a.daysLeft ?? 9999).compareTo(b.daysLeft ?? 9999);
        if (byDays != 0) return byDays;
        final byTitle = a.event.title.compareTo(b.event.title);
        if (byTitle != 0) return byTitle;
        return a.key.compareTo(b.key);
      });

    final count = bandCandidates.length;
    final bandArea = 4 *
        (bandCandidates.first.outer * bandCandidates.first.outer -
            bandCandidates.first.inner * bandCandidates.first.inner);
    // 오늘 영역 마커도 같은 반발 보정을 받되, 좁은 영역에서
    // 서로 겹치지 않도록 최소 간격을 조금 더 크게 잡는다.
    final minDistance = entry.key == 99
        ? (math.sqrt(bandArea * scaleX * scaleY / count) * 0.85).clamp(
            0.034,
            0.10,
          )
        : (math.sqrt(bandArea * scaleX * scaleY / count) * 0.72).clamp(
            0.026,
            0.10,
          );

    for (var i = 0; i < count; i++) {
      final candidate = bandCandidates[i];
      // 의미 군집 안에서 제목 순위대로 각도를 고르게 나누고,
      // 반경은 남은 기간에 구간 안 순위를 섞어 같은 날짜 마커가
      // 한 반경에 몰리지 않게 구간 면적 전체로 분산한다.
      final sector = clusterByEvent[candidate.event.id];
      final rank = categoryRank[candidate.event.id] ?? 0.5;
      final angle = sector == null
          ? radarCategoryAngle(candidate.event.category)
          : sector.start + sector.width * (0.08 + 0.84 * rank);
      final bandUnit = count == 1 ? 0.5 : i / (count - 1);
      final blendedUnit =
          (candidate.dateUnit.clamp(0.0, 1.0) * 0.45 + bandUnit * 0.55)
              .clamp(0.0, 1.0);
      final inner = candidate.inner + 0.018;
      final outer = candidate.outer - 0.018;
      final fraction = math.sqrt(
        inner * inner + blendedUnit * (outer * outer - inner * inner),
      );
      final dx = math.cos(angle);
      final dy = math.sin(angle);
      final scale = fraction / math.max(dx.abs(), dy.abs());
      placements.add(
        _RadarPlacement(
          candidate: candidate,
          x: dx * scale,
          y: dy * scale,
          minDistance: minDistance,
          sectorStart: sector?.start,
          sectorEnd: sector?.end,
        ),
      );
    }
  }

  // 점끼리 겹치지 않게 서로 밀어내되, 각 점은 자기 날짜 구간 안에 머문다.
  for (var iteration = 0; iteration < 90; iteration++) {
    var moved = false;
    for (var i = 0; i < placements.length; i++) {
      for (var j = i + 1; j < placements.length; j++) {
        final a = placements[i];
        final b = placements[j];
        final wanted = math.min(a.minDistance, b.minDistance);
        var dx = (b.x - a.x) * scaleX;
        var dy = (b.y - a.y) * scaleY;
        var distance = math.sqrt(dx * dx + dy * dy);
        if (distance >= wanted) continue;
        if (distance < 0.0001) {
          final angle = radarCategoryAngle(a.candidate.event.category);
          dx = math.cos(angle);
          dy = math.sin(angle);
          distance = 0.0001;
        }
        final push = (wanted - distance) * 0.28;
        final ux = dx / distance / scaleX;
        final uy = dy / distance / scaleY;
        a.x -= ux * push;
        a.y -= uy * push;
        b.x += ux * push;
        b.y += uy * push;
        moved = true;
      }
    }
    for (final placement in placements) {
      placement.clampToBand();
    }
    if (!moved) break;
  }

  // 오늘 마커는 반발 보정만으로는 좁은 영역에서 겹칠 수 있어
  // 오늘 영역 안에 격자로 펼쳐 최소 간격을 보장한다.
  final todayPlacements =
      placements.where((p) => p.candidate.band == 99).toList()
        ..sort((a, b) {
          final byEvent =
              a.candidate.event.title.compareTo(b.candidate.event.title);
          if (byEvent != 0) return byEvent;
          return (a.candidate.kind?.index ?? 3)
              .compareTo(b.candidate.kind?.index ?? 3);
        });
  if (todayPlacements.isNotEmpty) {
    final count = todayPlacements.length;
    // 패널 가로/세로 비율에 맞춰 열 수를 정한다.
    final cols = math.max(
      1,
      math.sqrt(count * math.max(0.6, math.min(1.8, aspect))).ceil(),
    );
    final rows = (count / cols).ceil();
    // 오늘 범위에서는 오늘 영역이 넓어 격자도 넓게 펼친다.
    final extent = todayPlacements.first.candidate.outer > 0.5 ? 0.78 : 0.20;
    for (var i = 0; i < count; i++) {
      final col = i % cols;
      final row = i ~/ cols;
      final placement = todayPlacements[i];
      placement.x = cols == 1 ? 0 : -extent + (2 * extent) * col / (cols - 1);
      placement.y = rows == 1 ? 0 : -extent + (2 * extent) * row / (rows - 1);
      // 중심 마커와 정확히 겹치지 않게 살짝 비킨다.
      if (placement.x.abs() < 0.02 && placement.y.abs() < 0.02) {
        placement.x = 0.035;
      }
    }
  }

  // 즐겨찾기는 메인(중심 쪽)에 배치해 먼저 눈에 띄게 한다.
  // 오늘 영역 마커는 격자 배치를 유지한다.
  for (final placement in placements) {
    if (placement.candidate.band == 99) continue;
    if (!favoriteIds.contains(placement.candidate.event.id)) continue;
    final radius = math.max(placement.x.abs(), placement.y.abs());
    if (radius < 0.0001) continue;
    final target = math.max(0.30, radius * 0.55);
    if (target < radius) {
      placement.x *= target / radius;
      placement.y *= target / radius;
    }
  }

  // 같은 이벤트 마커는 날짜 구간보다 서로 붙는 것을 우선해
  // 가장 가까운 날짜 마커 주변에 모아 배치한다.
  if (groupMode) {
    final byEvent = <String, List<_RadarPlacement>>{};
    for (final placement in placements) {
      if (placement.candidate.kind == null) continue;
      byEvent
          .putIfAbsent(placement.candidate.event.id, () => [])
          .add(placement);
    }
    for (final group in byEvent.values) {
      if (group.length < 2) continue;
      // 지난 시작일(회색)은 기준점이 되지 않게 미래 날짜를 먼저 둔다.
      group.sort((a, b) {
        int key(_RadarPlacement p) {
          final d = p.candidate.daysLeft ?? 9999;
          return d < 0 ? 9999 : d;
        }

        return key(a).compareTo(key(b));
      });
      final anchor = group.first;
      final anchorKind = anchor.candidate.kind!.index;
      for (final placement in group.skip(1)) {
        final diff = placement.candidate.kind!.index - anchorKind;
        placement.x = (anchor.x + diff * 0.042).clamp(-0.95, 0.95);
        placement.y = (anchor.y + diff * 0.028).clamp(-0.95, 0.95);
      }
    }
  }

  placements.sort((a, b) {
    final byIndex =
        a.candidate.originalIndex.compareTo(b.candidate.originalIndex);
    if (byIndex != 0) return byIndex;
    return (a.candidate.kind?.index ?? 3)
        .compareTo(b.candidate.kind?.index ?? 3);
  });
  return [
    for (final placement in placements)
      _RadarMarker(
        event: placement.candidate.event,
        kind: placement.candidate.kind,
        daysLeft: placement.candidate.daysLeft,
        angle: math.atan2(placement.y, placement.x),
        fraction: math.max(placement.x.abs(), placement.y.abs()),
        x: placement.x,
        y: placement.y,
      ),
  ];
}

/// 레이더 패널 배경색(검은색). 확대·이동 중 드러나는 영역도 같은 색으로 채운다.
/// 마커 색상은 날짜 종류 색상(시작 초록·마감 빨강·발표 파랑)을 따르고, 날짜 없는 항목은 [?]/[!]로 표시한다. 지난 이벤트는 표시하지 않는다.
const radarPanelColor = Color(0xFF000000);

class RadarView extends StatefulWidget {
  const RadarView({
    super.key,
    required this.events,
    required this.favoriteIds,
    required this.isLoggedIn,
    required this.onToggleFavorite,
    required this.onLogin,
    required this.active,
  });

  final List<PrizeEvent> events;
  final Set<String> favoriteIds;
  final bool isLoggedIn;
  final void Function(PrizeEvent) onToggleFavorite;
  final VoidCallback onLogin;
  final bool active;

  @override
  State<RadarView> createState() => _RadarViewState();
}

class _RadarViewState extends State<RadarView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scan;
  final TransformationController _zoom = TransformationController();
  _RadarMarker? _selected;
  String? _category;
  bool _favoritesOnly = false;
  final Set<_RadarRange> _ranges = {_RadarRange.week}; // 기본 일주일, 복수 선택
  final Set<_RadarKind> _kindFilters = {}; // 비어 있으면 전체, 복수 선택
  String? _missingSymbolFilter; // '?' 추적중 / '!' 직접 확인 필요
  _RadarKind? _missingKindFilter; // 누락 날짜 종류
  bool _filterPanelOpen = true; // 상단 토글 필터 그룹 패널 펼침 여부
  final _filterPanelScrollCtrl = ScrollController();
  final _searchCtrl = TextEditingController();
  String _query = ''; // 엔터/검색 버튼으로 실행한 검색어 (타이핑 중에는 미반영)
  bool _similarOnly = false; // 정확 일치가 없어 비슷한 결과만 표시 중

  /// 접힌 패널 배지에 표시할 적용 중 필터 개수
  int get _activeFilterCount =>
      _kindFilters.length +
      (_missingSymbolFilter != null ? 1 : 0) +
      (_favoritesOnly ? 1 : 0) +
      (_category != null ? 1 : 0) +
      (_query.isNotEmpty ? 1 : 0);

  void _zoomBy(double factor, Size size) {
    final current = _zoom.value.getMaxScaleOnAxis();
    final target = (current * factor).clamp(1.0, 4.0);
    if (target == current) return;
    final ratio = target / current;
    final center = Offset(size.width / 2, size.height / 2);
    // 화면 중심 기준으로 확대/축소
    final next = Matrix4.translationValues(center.dx, center.dy, 0) *
        Matrix4.diagonal3Values(ratio, ratio, 1) *
        Matrix4.translationValues(-center.dx, -center.dy, 0) *
        _zoom.value;
    // 패널이 화면을 항상 덮도록 이동 범위를 제한해 흰 여백이 드러나지 않게 한다.
    next.setEntry(
      0,
      3,
      next.entry(0, 3).clamp(size.width * (1 - target), 0.0),
    );
    next.setEntry(
      1,
      3,
      next.entry(1, 3).clamp(size.height * (1 - target), 0.0),
    );
    _zoom.value = next;
  }

  void _resetZoom() => _zoom.value = Matrix4.identity();

  @override
  void initState() {
    super.initState();
    _scan = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8), // 한 바퀴 8초로 천천히
    );
    if (widget.active) _scan.repeat();
  }

  @override
  void didUpdateWidget(RadarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 로그아웃하면 숨겨지는 "즐겨찾기만" 필터도 함께 끈다.
    if (!widget.isLoggedIn && _favoritesOnly) _favoritesOnly = false;
    if (widget.active && !_scan.isAnimating) {
      _scan.repeat();
    } else if (!widget.active && _scan.isAnimating) {
      _scan.stop(); // 탭을 벗어나면 애니메이션 정리
    }
  }

  @override
  void dispose() {
    _scan.dispose();
    _zoom.dispose();
    _filterPanelScrollCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// 레이더 오버레이 필터 박스 (날짜 종류·기간 공용)
  Widget _radarFilterBox(List<Widget> items) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        border: Border.all(color: const Color(0xFF1E7A46)),
      ),
      padding: const EdgeInsets.all(4),
      child: Row(mainAxisSize: MainAxisSize.min, children: items),
    );
  }

  Widget _radarFilterItem({
    required String label,
    required bool selected,
    required Color selectedColor,
    required VoidCallback onTap,
    Color? dotColor,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: MediaQuery.sizeOf(context).width < 430 ? 6 : 8,
          vertical: 7,
        ),
        color: selected ? selectedColor : Colors.transparent,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (dotColor != null) ...[
              Container(
                width: 8,
                height: 8,
                color: selected ? Colors.white : dotColor,
              ),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : const Color(0xFF7FE3A8),
                fontSize: MediaQuery.sizeOf(context).width < 430 ? 12 : 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _runRadarSearch() {
    setState(() {
      _query = _searchCtrl.text.trim();
      _selected = null;
    });
  }

  void _clearRadarSearch() {
    setState(() {
      _searchCtrl.clear();
      _query = '';
      _similarOnly = false;
      _selected = null;
    });
  }

  /// 레이더 점을 누르면 이벤트 상세를 모달로 띄운다.
  /// 오른쪽 위 X 버튼과 바깥 영역 탭으로 닫을 수 있다.
  /// 모달 안에서 이전/다음 버튼으로 탐지된 이벤트를 페이징해 넘겨 볼 수 있다.
  void _openMarkerModal(_RadarMarker marker, List<_RadarMarker> markers) {
    // 전체 필터에서는 같은 이벤트 마커가 여러 개라 모달 페이징은
    // 이벤트 단위로 중복을 제거한다(누른 마커를 첫 항목으로).
    final seen = <String>{marker.event.id};
    final list = <_RadarMarker>[
      marker,
      for (final m in markers)
        if (seen.add(m.event.id)) m,
    ];
    var index = 0;
    if (index < 0) index = 0;
    // 모달 안에서 즐겨찾기를 바꾼 항목은 그 상태를 기억해 페이지를
    // 오가도 별 표시가 되돌아가지 않게 한다.
    final favoriteOverrides = <String, bool>{};
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) {
        final size = MediaQuery.sizeOf(dialogContext);
        final wide = size.width >= 700;
        return Dialog(
          insetPadding: EdgeInsets.symmetric(
            horizontal: wide ? 32 : 16,
            vertical: wide ? 28 : 20,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 520,
              maxHeight: size.height * 0.88,
            ),
            child: StatefulBuilder(
              builder: (context, setModalState) {
                final marker = list[index];
                final e = marker.event;
                final isFavorite = favoriteOverrides[e.id] ??
                    widget.favoriteIds.contains(e.id);
                final statusText = marker.daysLeft == null
                    ? marker.kindLabel
                    : '${marker.kindLabel} · '
                        '${marker.daysLeft == 0 ? '오늘' : 'D-${marker.daysLeft}'}';
                return SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 8, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            SquareDot(
                              color: marker.color,
                              size: marker.kind == null ? 15 : 11,
                              symbol: marker.kind == null
                                  ? marker.event.missingDateSymbol
                                  : null,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                statusText,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: marker.color,
                                ),
                              ),
                            ),
                            IconButton(
                              icon: Icon(
                                isFavorite ? Icons.star : Icons.star_border,
                                color: isFavorite ? favoriteStarColor : Colors.grey,
                              ),
                              tooltip: isFavorite ? '즐겨찾기 삭제' : '즐겨찾기 추가',
                              onPressed: () {
                                widget.onToggleFavorite(e);
                                if (widget.isLoggedIn) {
                                  setModalState(
                                    () => favoriteOverrides[e.id] = !isFavorite,
                                  );
                                }
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: '닫기',
                              onPressed: () => Navigator.of(context).pop(),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                prizeLabel(e),
                                style: const TextStyle(
                                  fontSize: 20,
                                  height: 1.35,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              if (e.displayName != prizeLabel(e)) ...[
                                const SizedBox(height: 6),
                                Text(
                                  e.displayName,
                                  style: TextStyle(
                                    fontSize: 15,
                                    height: 1.4,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 10),
                              Text(
                                e.category,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                              const SizedBox(height: 10),
                              PeriodLines(event: e, fontSize: 14),
                              if (list.length > 1) ...[
                                const SizedBox(height: 16),
                                // 탐지된 이벤트 페이징: 이전/다음 + 현재/전체 표시.
                                // 좁은 화면에서도 버튼이 잘리지 않게 가운데 둔다.
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.chevron_left),
                                      tooltip: '이전 이벤트',
                                      onPressed: index > 0
                                          ? () =>
                                              setModalState(() => index -= 1)
                                          : null,
                                    ),
                                    Text(
                                      '${index + 1} / ${list.length}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: Colors.grey.shade700,
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.chevron_right),
                                      tooltip: '다음 이벤트',
                                      onPressed: index < list.length - 1
                                          ? () =>
                                              setModalState(() => index += 1)
                                          : null,
                                    ),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 12),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                    child: const Text('닫기'),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton.icon(
                                    onPressed: () => openEventLink(context, e),
                                    icon:
                                        const Icon(Icons.open_in_new, size: 18),
                                    label: const Text('이벤트 페이지로 이동'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// 오버레이 컨트롤이 점을 가리지 않도록, 점이 찍히는 영역을
  /// 패널 가장자리에서 안쪽으로 잡는다. 패널 배경 자체는 화면 전체를 채운다.
  Rect _plotRect(Size size) {
    // 필터 그룹 패널을 접으면 위쪽 여백을 줄여 레이더를 더 넓게 쓴다.
    // 좁은 화면에서는 패널이 두 줄로 접히므로 그만큼 여백을 더 둔다.
    final top = !_filterPanelOpen
        ? 50.0
        : size.width < 520
            ? 84.0
            : 62.0;
    const bottom = 14.0;
    final rect = Rect.fromLTRB(10, top, size.width - 10, size.height - bottom);
    // 아주 낮은 화면에서도 영역이 뒤집히지 않게 최소 높이를 보장한다.
    if (rect.height < 120) {
      return Rect.fromLTRB(
        10,
        56,
        size.width - 10,
        math.max(176.0, size.height - 56),
      );
    }
    return rect;
  }

  /// 범례 토글: 누르면 그 상태만 거르고, 다시 누르면 해제한다.
  Widget _legendToggle({
    required Widget marker,
    required String label,
    required bool selected,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.28) : null,
          border: Border.all(
            color: selected ? color : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            marker,
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                color: const Color(0xFFD9F7E5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 필터 그룹 패널 접기/펼치기 버튼. 접힌 상태에서는 적용 중
  /// 필터 개수를 배지로 보여준다.
  Widget _filterPanelToggle() {
    final count = _activeFilterCount;
    return Tooltip(
      message: _filterPanelOpen ? '필터 패널 숨기기' : '필터 패널 보기',
      child: InkWell(
        onTap: () => setState(() => _filterPanelOpen = !_filterPanelOpen),
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.85),
            border: Border.all(color: const Color(0xFF1E7A46)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.tune, size: 17, color: Color(0xFF7FE3A8)),
              if (!_filterPanelOpen && count > 0) ...[
                const SizedBox(width: 5),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  color: const Color(0xFF03C75A),
                  child: Text(
                    '$count',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
              Icon(
                _filterPanelOpen
                    ? Icons.keyboard_arrow_up
                    : Icons.keyboard_arrow_down,
                size: 17,
                color: const Color(0xFF7FE3A8),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _overlayPill(Widget child) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        border: Border.all(color: const Color(0xFF1E7A46)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    var filtered = widget.events.where((e) {
      if (_category != null && e.category != _category) return false;
      if (_favoritesOnly && !widget.favoriteIds.contains(e.id)) return false;
      return true;
    }).toList();
    // 레이더 검색: Search 탭과 같은 규칙. 정확 일치가 있으면 그것만,
    // 없으면 카테고리·즐겨찾기 필터가 없을 때만 비슷한 결과를 보여준다.
    if (_query.isNotEmpty) {
      final results = semanticSearch(filtered, _query);
      final exact = results.where((r) => r.exact).toList();
      if (exact.isNotEmpty) {
        _similarOnly = false;
        filtered = [for (final r in exact) r.event];
      } else if (_category == null && !_favoritesOnly && results.isNotEmpty) {
        _similarOnly = true;
        filtered = [for (final r in results) r.event];
      } else {
        _similarOnly = false;
        filtered = const [];
      }
    } else {
      _similarOnly = false;
    }
    // 레이더 패널이 가용 화면 전체를 꽉 채운다 (정사각형으로 줄이지 않음).
    // 모바일 세로에서는 세로로, 태블릿/PC 가로에서는 가로로 길게 늘어난다.
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final plotRect = _plotRect(size);
        final markers = buildRadarMarkers(
          filtered,
          _ranges,
          kindFilters: _kindFilters,
          favoriteIds: widget.favoriteIds,
          missingSymbolFilter: _missingSymbolFilter,
          missingKindFilter: _missingKindFilter,
          aspect: plotRect.width / plotRect.height,
        );
        final rangeText = _RadarRange.values
            .where(_ranges.contains)
            .map((r) => r.label)
            .join('·');
        final statusText = markers.isEmpty
            ? (_query.isNotEmpty
                ? '"$_query" 검색 결과가 없습니다.'
                : _favoritesOnly
                    ? '$rangeText 범위 즐겨찾기 이벤트가 없습니다.'
                    : '$rangeText 범위 탐지된 이벤트가 없습니다.')
            : size.width < 520
                ? '${markers.map((m) => m.event.id).toSet().length}개 탐지 중'
                : '${_query.isNotEmpty ? '"$_query" ${_similarOnly ? '비슷한 검색 결과' : '검색 결과'} · ' : ''}${_favoritesOnly ? '즐겨찾기 · ' : ''}$rangeText · '
                    '${_kindFilters.isNotEmpty ? (_RadarKind.values.where(_kindFilters.contains).map((k) => k.shortLabel).join('·')) : (_missingSymbolFilter != null ? '${_missingKindFilter?.shortLabel ?? ''} ${_missingSymbolFilter == '?' ? '추적중' : '직접 확인 필요'}' : '전체')} · '
                    '이벤트 ${markers.map((m) => m.event.id).toSet().length}개 탐지 중 · 사각 마커를 눌러 상세를 보세요.';
        return Stack(
          children: [
            // 확대·이동 중에도 패널과 같은 배경색이 화면 전체를 채운다.
            const Positioned.fill(child: ColoredBox(color: radarPanelColor)),
            // 확대/축소/이동: 핀치·마우스 휠·드래그 (패널 전체가 대상)
            Positioned.fill(
              child: InteractiveViewer(
                transformationController: _zoom,
                minScale: 1,
                maxScale: 4,
                // 패널 밖으로 끌려 나가 흰 바탕이 보이지 않게 여유 이동을 없앤다.
                boundaryMargin: EdgeInsets.zero,
                clipBehavior: Clip.hardEdge,
                child: GestureDetector(
                  onTapDown: (details) {
                    _RadarMarker? nearest;
                    var best = 38.0; // 넉넉한 클릭 판정 영역
                    for (final m in markers) {
                      final d = (m.position(plotRect) - details.localPosition)
                          .distance;
                      if (d < best) {
                        best = d;
                        nearest = m;
                      }
                    }
                    setState(() => _selected = nearest);
                    if (nearest != null) {
                      _openMarkerModal(nearest, markers);
                    }
                  },
                  child: AnimatedBuilder(
                    animation: _scan,
                    builder: (_, __) => CustomPaint(
                      size: size,
                      painter: _RadarPainter(
                        markers: markers,
                        selected: _selected,
                        rings: _ranges
                            .reduce((a, b) => a.index > b.index ? a : b)
                            .rings,
                        plotRect: plotRect,
                        sweepAngle: _scan.value * 2 * math.pi - math.pi / 2,
                        showGroupLines: _missingSymbolFilter == null &&
                            _kindFilters.length != 1,
                        favoriteIds: widget.favoriteIds,
                        todayFraction: _ranges.length == 1 &&
                                _ranges.contains(_RadarRange.today)
                            ? 0.90
                            : 0.26,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 범례 필터 패널 (위쪽 오버레이). 세로가 짧아도 숨기지 않고,
            // 패널이 화면을 넘으면 안에서 스크롤해 전부 볼 수 있게 한다.
            Positioned(
              left: 12,
              right: 12,
              top: 8,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _filterPanelToggle(),
                  const SizedBox(width: 8),
                  if (_filterPanelOpen)
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _overlayPill(
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: math.min(120.0, size.height * 0.35),
                            ),
                            child: Scrollbar(
                              controller: _filterPanelScrollCtrl,
                              thumbVisibility: true,
                              child: SingleChildScrollView(
                                controller: _filterPanelScrollCtrl,
                                padding: const EdgeInsets.only(right: 10),
                                child: Wrap(
                                  spacing: size.width < 520 ? 10 : 16,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    // 레이더 검색: 엔터/검색 버튼으로만 실행,
                                    // 추천 없음. 지우면 전체로 돌아온다.
                                    SizedBox(
                                      width: size.width < 520 ? 190 : 230,
                                      child: TextField(
                                        controller: _searchCtrl,
                                        onSubmitted: (_) => _runRadarSearch(),
                                        style: const TextStyle(
                                          color: Color(0xFFD9F7E5),
                                          fontSize: 13,
                                        ),
                                        decoration: InputDecoration(
                                          isDense: true,
                                          hintText: '레이더 검색',
                                          hintStyle: const TextStyle(
                                            color: Color(0xFF7FE3A8),
                                            fontSize: 13,
                                          ),
                                          enabledBorder:
                                              const OutlineInputBorder(
                                            borderSide: BorderSide(
                                                color: Color(0xFF1E7A46)),
                                          ),
                                          focusedBorder:
                                              const OutlineInputBorder(
                                            borderSide: BorderSide(
                                                color: Color(0xFF4DFF9D)),
                                          ),
                                          contentPadding:
                                              const EdgeInsets.symmetric(
                                                  horizontal: 8, vertical: 8),
                                          suffixIcon: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (_query.isNotEmpty)
                                                IconButton(
                                                  icon: const Icon(Icons.close,
                                                      size: 16,
                                                      color:
                                                          Color(0xFF7FE3A8)),
                                                  tooltip: '검색 지우기',
                                                  onPressed:
                                                      _clearRadarSearch,
                                                ),
                                              IconButton(
                                                icon: const Icon(Icons.search,
                                                    size: 17,
                                                    color: Color(0xFF7FE3A8)),
                                                tooltip: '검색',
                                                onPressed: _runRadarSearch,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    // 왼쪽 범례 자체가 토글 필터다.
                                    // 전체가 첫 번째, 그다음 시작/마감/발표와
                                    // [?]/[!] 날짜 없음 상태 순서다.
                                    _legendToggle(
                                      marker: Icon(
                                          _kindFilters.isEmpty &&
                                                  _missingSymbolFilter ==
                                                      null &&
                                                  !_favoritesOnly &&
                                                  _category == null &&
                                                  _query.isEmpty
                                              ? Icons.check_circle
                                              : Icons.radar,
                                          size: 14,
                                          color: const Color(0xFF7FE3A8)),
                                      label: '전체(시작·마감·발표)',
                                      // 전체는 종류·상태·즐겨찾기 필터가
                                      // 모두 해제된 상태일 때만 선택 표시.
                                      // 기간 필터(오늘/내일/일주일/한달/한달↑)는 유지한다.
                                      selected: !_favoritesOnly &&
                                          _kindFilters.isEmpty &&
                                          _missingSymbolFilter == null &&
                                          _category == null &&
                                          _query.isEmpty,
                                      color: const Color(0xFF03C75A),
                                      onTap: () => setState(() {
                                        _favoritesOnly = false;
                                        _kindFilters.clear();
                                        _missingSymbolFilter = null;
                                        _missingKindFilter = null;
                                        _category = null;
                                        _searchCtrl.clear();
                                        _query = '';
                                        _similarOnly = false;
                                        _selected = null;
                                      }),
                                    ),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 13,
                                          height: 13,
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                              color: const Color(0xFF4DFF9D),
                                              width: 1.6,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                        const Text(
                                          '오늘 영역',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: Color(0xFFD9F7E5),
                                          ),
                                        ),
                                      ],
                                    ),
                                    // 전체 필터 점선 연결 범례
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const SquareDot(
                                            color: startColor, size: 8),
                                        for (var i = 0; i < 2; i++) ...[
                                          Container(
                                            width: 4,
                                            height: 1.6,
                                            margin: const EdgeInsets.symmetric(
                                                horizontal: 1.5),
                                            color: const Color(0xFFD9F7E5),
                                          ),
                                        ],
                                        const SquareDot(
                                            color: endColor, size: 8),
                                        for (var i = 0; i < 2; i++) ...[
                                          Container(
                                            width: 4,
                                            height: 1.6,
                                            margin: const EdgeInsets.symmetric(
                                                horizontal: 1.5),
                                            color: const Color(0xFFD9F7E5),
                                          ),
                                        ],
                                        const SquareDot(
                                            color: announceColor, size: 8),
                                        const SizedBox(width: 5),
                                        const Text(
                                          '같은 이벤트(전체)',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: Color(0xFFD9F7E5),
                                          ),
                                        ),
                                      ],
                                    ),
                                    // 범례 한 줄: ■ 시작 ■ 마감 ■ 발표 ? 추적중 ! 확인 필요
                                    for (final k in _RadarKind.values)
                                      _legendToggle(
                                        marker:
                                            SquareDot(color: k.color, size: 11),
                                        label: k.shortLabel,
                                        selected: _kindFilters.contains(k),
                                        color: k.color,
                                        onTap: () => setState(() {
                                          if (!_kindFilters.remove(k)) {
                                            _kindFilters.add(k);
                                          }
                                          _missingSymbolFilter = null;
                                          _missingKindFilter = null;
                                          _selected = null;
                                        }),
                                      ),
                                    _legendToggle(
                                      marker: const Text('?',
                                          style: TextStyle(
                                              color: Color(0xFFD9F7E5),
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600)),
                                      label: '추적중',
                                      selected: _missingSymbolFilter == '?',
                                      color: const Color(0xFF4DFF9D),
                                      onTap: () => setState(() {
                                        _missingSymbolFilter =
                                            _missingSymbolFilter == '?'
                                                ? null
                                                : '?';
                                        _missingKindFilter = null;
                                        _kindFilters.clear();
                                        _selected = null;
                                      }),
                                    ),
                                    _legendToggle(
                                      marker: const Text('!',
                                          style: TextStyle(
                                              color: Color(0xFFD9F7E5),
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600)),
                                      label: '확인 필요',
                                      selected: _missingSymbolFilter == '!',
                                      color: const Color(0xFFE5484D),
                                      onTap: () => setState(() {
                                        _missingSymbolFilter =
                                            _missingSymbolFilter == '!'
                                                ? null
                                                : '!';
                                        _missingKindFilter = null;
                                        _kindFilters.clear();
                                        _selected = null;
                                      }),
                                    ),
                                    // 즐겨찾기 토글
                                    Container(
                                      width: 1,
                                      height: 16,
                                      color: const Color(0xFF1E7A46),
                                    ),
                                    _legendToggle(
                                      marker: const Icon(Icons.star,
                                          size: 13, color: favoriteStarColor),
                                      label: '즐겨찾기',
                                      selected: _favoritesOnly,
                                      color: favoriteStarColor,
                                      onTap: () {
                                        if (!widget.isLoggedIn) {
                                          widget.onLogin();
                                          return;
                                        }
                                        setState(() {
                                          // 즐겨찾기만 토글: 종류·날짜·
                                          // 의미 군집 배치와 함께 동작한다.
                                          _favoritesOnly = !_favoritesOnly;
                                          _selected = null;
                                        });
                                      },
                                    ),
                                    Container(
                                      width: 1,
                                      height: 16,
                                      color: const Color(0xFF1E7A46),
                                    ),
                                    // 날짜 구간 복수 선택 (합집합 표시)
                                    for (final r in _RadarRange.values)
                                      _legendToggle(
                                        marker: const SizedBox.shrink(),
                                        label: r.label,
                                        selected: _ranges.contains(r),
                                        color: const Color(0xFF4DFF9D),
                                        onTap: () => setState(() {
                                          if (_ranges.contains(r)) {
                                            if (_ranges.length > 1) {
                                              _ranges.remove(r);
                                            }
                                          } else {
                                            _ranges.add(r);
                                          }
                                          _selected = null;
                                        }),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // 탐지 상태는 오른쪽 아래에 두고, 길면 가로 스크롤로 전부 볼 수 있게 한다.
            Positioned(
              right: 12,
              bottom: 12,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: size.width * 0.8),
                child: _overlayPill(
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Text(
                      statusText,
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        color: Color(0xFFD9F7E5),
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 레이더 위에 고정되는 작은 오버레이 버튼 (확대/축소/초기화)
class _RadarOverlayButton extends StatelessWidget {
  const _RadarOverlayButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.85),
            border: Border.all(color: const Color(0xFF1E7A46)),
          ),
          child: Icon(icon, size: 20, color: const Color(0xFF7FE3A8)),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  const _RadarPainter({
    required this.markers,
    required this.selected,
    required this.rings,
    required this.plotRect,
    required this.sweepAngle,
    this.showGroupLines = false,
    this.todayFraction = 0.26,
    this.favoriteIds = const {},
  });

  final List<_RadarMarker> markers;
  final _RadarMarker? selected;
  final List<(double, String)> rings;

  /// 링과 점이 찍히는 직사각형 영역 (오버레이 컨트롤만큼 안쪽).
  /// 패널 배경은 이 영역 밖까지 화면 전체를 채운다.
  final Rect plotRect;
  final double sweepAngle;

  /// 전체 필터에서 같은 이벤트의 시작·마감·발표 마커를 점선으로 잇는다.
  final bool showGroupLines;

  /// 오늘 영역 크기 비율 (오늘 범위에서는 넓게).
  final double todayFraction;

  /// 즐겨찾기 마커 별 표기용.
  final Set<String> favoriteIds;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final center = plotRect.center;
    // 각진 사각형 패널 (rounded 금지)
    canvas.drawRect(rect, Paint()..color = radarPanelColor);
    canvas.clipRect(rect);

    // 점 영역 경계만 옅게 표시한다. 중앙에서 곧게 뻗는 방사선은 쓰지 않는다.
    canvas.drawRect(
      plotRect,
      Paint()
        ..color = const Color(0xFF1F2937)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // 동심 사각형 링 + 라벨
    final ringPaint = Paint()
      ..color = const Color(0xFF2F5D43)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    for (final (fraction, label) in rings) {
      final r = Rect.fromCenter(
        center: center,
        width: plotRect.width * fraction,
        height: plotRect.height * fraction,
      );
      canvas.drawRect(r, ringPaint);
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Color(0xFF7FE3A8),
            fontSize: 11,
            fontWeight: FontWeight.w700,
            fontFamily: 'Pretendard',
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      // 레이블은 링 왼쪽 아래 안쪽에 배경과 함께 둬 마커·카테고리
      // 레이블과 겹쳐도 읽히게 한다.
      final labelOffset = Offset(r.left + 5, r.bottom - tp.height - 4);
      canvas.drawRect(
        Rect.fromLTWH(
          labelOffset.dx - 3,
          labelOffset.dy - 1,
          tp.width + 6,
          tp.height + 2,
        ),
        Paint()..color = const Color(0xCC000000),
      );
      tp.paint(canvas, labelOffset);
    }

    // 의미 군집: 카테고리 구역·레이블 없이, 중앙 오늘 기준점에서
    // 마인드맵 가지처럼 직각으로 꺾여 군집 노드와 이벤트로 연결한다.
    // 중앙에서 사방으로 곧게 뻗는 방사형 선은 그리지 않는다.
    {
      final uniqueEvents = <String, PrizeEvent>{};
      for (final m in markers) {
        uniqueEvents[m.event.id] = m.event;
      }
      final (clusters, clusterByEvent, _) =
          radarClusters(uniqueEvents.values.toList());

      // 마인드맵 다이어그램을 그리는 게 아니라, 오늘 기준점에서
      // 마커로 잇는 선만 가지 느낌의 직각 점선으로 그린다.
      void drawElbow(Offset from, Offset to, Paint paint) {
        final elbow = Offset(to.dx, from.dy);
        void dashed(Offset a, Offset b) {
          final total = (b - a).distance;
          if (total < 1) return;
          var drawn = 0.0;
          while (drawn < total) {
            final end = drawn + 5;
            canvas.drawLine(
              Offset.lerp(a, b, drawn / total)!,
              Offset.lerp(a, b, end.clamp(0, total) / total)!,
              paint,
            );
            drawn += 9;
          }
        }

        dashed(from, elbow);
        dashed(elbow, to);
      }

      final branchPaint = Paint()
        ..color = const Color(0xFF2F8F5B).withValues(alpha: 0.55)
        ..strokeWidth = 1.6;
      final twigPaint = Paint()
        ..color = const Color(0xFF2F8F5B).withValues(alpha: 0.20)
        ..strokeWidth = 1;
      final nodeByCluster = <int, Offset>{};
      for (final cluster in clusters) {
        final node = center +
            Offset(math.cos(cluster.center) * plotRect.width * 0.34,
                math.sin(cluster.center) * plotRect.height * 0.34);
        nodeByCluster[cluster.index] = node;
        // 노드 박스는 그리지 않고 가지 선만 잇는다.
        drawElbow(center, node, branchPaint);
      }
      final anchored = <String>{};
      for (final m in markers) {
        if (!anchored.add(m.event.id)) continue;
        final cluster = clusterByEvent[m.event.id];
        if (cluster == null) continue;
        final node = nodeByCluster[cluster.index];
        if (node == null) continue;
        drawElbow(node, m.position(plotRect), twigPaint);
      }
    }

    // 오늘 영역: 중심 쪽 사각형 테두리 구역 + 레이블.
    // 오늘 날짜 이벤트 마커는 이 영역 안에 찍힌다.
    final todayRect = Rect.fromCenter(
      center: center,
      width: plotRect.width * todayFraction,
      height: plotRect.height * todayFraction,
    );
    canvas.drawRect(
      todayRect,
      Paint()..color = const Color(0xFF4DFF9D).withValues(alpha: 0.10),
    );
    canvas.drawRect(
      todayRect,
      Paint()
        ..color = const Color(0xFF4DFF9D)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
    final todayTp = TextPainter(
      text: const TextSpan(
        text: '오늘',
        style: TextStyle(
          color: Color(0xFF4DFF9D),
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    // 레이블은 오늘 영역 밖에 배경과 함께 두어 마커와 겹쳐도 읽히게 한다.
    // 오늘 범위처럼 영역이 넓으면 안쪽 왼쪽 위에 둔다.
    final todayLabelOffset = todayFraction > 0.5
        ? Offset(todayRect.left + 4, todayRect.top + 3)
        : Offset(todayRect.left, todayRect.top - todayTp.height - 5);
    canvas.drawRect(
      Rect.fromLTWH(
        todayLabelOffset.dx - 3,
        todayLabelOffset.dy - 1,
        todayTp.width + 6,
        todayTp.height + 2,
      ),
      Paint()..color = const Color(0xCC000000),
    );
    todayTp.paint(canvas, todayLabelOffset);

    // 스캔 효과: 방사형 빛줄기 대신 오늘 기준점에서 사각형 파동이
    // 바깥으로 퍼지는 형태로 표시한다.
    {
      final phase = (sweepAngle / (2 * math.pi)) % 1.0;
      for (var i = 0; i < 2; i++) {
        final t = (phase + i * 0.5) % 1.0;
        final fraction = 0.08 + t * 0.87;
        canvas.drawRect(
          Rect.fromCenter(
            center: center,
            width: plotRect.width * fraction,
            height: plotRect.height * fraction,
          ),
          Paint()
            ..color = const Color(0xFF4DFF9D).withValues(alpha: (1 - t) * 0.20)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
      }
    }

    // 중심 마커 (오늘)
    canvas.drawRect(
      Rect.fromCenter(center: center, width: 11, height: 11),
      Paint()..color = const Color(0xFF4DFF9D),
    );

    // 전체 필터: 같은 이벤트의 시작·마감·발표 마커만 점선으로 이어
    // 그래프처럼 연결한다(박스로 감싸지 않음). 마커보다 먼저 그려
    // 클릭 판정과 마커 표시를 방해하지 않는다.
    if (showGroupLines) {
      final byEvent = <String, List<_RadarMarker>>{};
      for (final m in markers) {
        if (m.kind == null) continue;
        byEvent.putIfAbsent(m.event.id, () => []).add(m);
      }
      final linePaint = Paint()
        ..color = const Color(0xFFD9F7E5).withValues(alpha: 0.55)
        ..strokeWidth = 1.4;
      for (final group in byEvent.values) {
        if (group.length < 2) continue;
        group.sort((a, b) => a.kind!.index.compareTo(b.kind!.index));
        final isSelectedGroup =
            selected != null && group.first.event.id == selected!.event.id;
        for (var i = 0; i + 1 < group.length; i++) {
          final from = group[i].position(plotRect);
          final to = group[i + 1].position(plotRect);
          // 화면을 가로지르는 긴 연결선은 기본으로 숨기고
          // 마커를 선택했을 때만 강조해 보여준다.
          final maxLength = math.min(plotRect.width, plotRect.height) * 0.28;
          if (!isSelectedGroup && (to - from).distance > maxLength) {
            continue;
          }
          // GRID 가정: 대각선이 아니라 수평·수직으로 직각으로 꺾는다.
          final elbow = (to.dx - from.dx).abs() >= (to.dy - from.dy).abs()
              ? Offset(to.dx, from.dy)
              : Offset(from.dx, to.dy);
          final points = [from, elbow, to];
          const dash = 5.0;
          const gap = 4.0;
          var carry = 0.0; // 꺾인 지점에서도 점선 간격 유지
          for (var j = 0; j + 1 < points.length; j++) {
            final a = points[j];
            final b = points[j + 1];
            final total = (b - a).distance;
            if (total < 1) continue;
            var drawn = -carry;
            while (drawn < total) {
              final start = math.max(drawn, 0.0);
              final end = math.min(drawn + dash, total);
              if (end > start) {
                canvas.drawLine(
                  Offset.lerp(a, b, start / total)!,
                  Offset.lerp(a, b, end / total)!,
                  linePaint,
                );
              }
              drawn += dash + gap;
            }
            carry = (total + carry) % (dash + gap);
          }
        }
      }
    }

    // 이벤트 마커: 사각형 3색, 스캔이 지나갈 때 진하게.
    // 오늘 마커가 많으면 크기를 줄여 격자 간격 안에서 겹치지 않게 한다.
    final todayCount = markers.where((m) => m.daysLeft == 0).length;
    for (final m in markers) {
      final pos = m.position(plotRect);
      // 사각형 파동이 마커 위치를 지날 때 강조한다.
      final phase = (sweepAngle / (2 * math.pi)) % 1.0;
      final pulseFraction = 0.08 + phase * 0.87;
      final diff = (m.fraction - pulseFraction).abs();
      final glow = math.exp(-diff * 7); // 파동이 지날 때 1, 멀어지면 0
      final isSelected = selected != null && m.event.id == selected!.event.id;
      final alpha = (0.65 + 0.35 * glow).clamp(0.0, 1.0);
      final markerSize = favoriteIds.contains(m.event.id)
          ? 17.0 + 5.0 * glow
          : m.kind == null
              ? 16.0 + 5.0 * glow
              : m.daysLeft == 0
                  ? (todayCount > 36
                          ? 6.0
                          : todayCount > 20
                              ? 7.5
                              : todayCount > 10
                                  ? 8.5
                                  : 9.5) +
                      3.0 * glow
                  : 10.0 + 5.0 * glow;

      if (isSelected) {
        canvas.drawRect(
          Rect.fromCenter(
            center: pos,
            width: markerSize + 12,
            height: markerSize + 12,
          ),
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
      final markerRect =
          Rect.fromCenter(center: pos, width: markerSize, height: markerSize);
      // 전부 사각형: 날짜 있는 마커는 종류 색으로 꽉 채우고,
      // 날짜 없는 마커는 색상 칸 안에 흰색 ?/!를 넣는다.
      canvas.drawRect(
        markerRect,
        Paint()..color = m.color.withValues(alpha: alpha),
      );
      // 기호는 전부 마커 사각형 안에 넣는다: 즐겨찾기는 노란 별,
      // 날짜 없음은 흰 ?(추적중)/!(확인 필요).
      final symbol = favoriteIds.contains(m.event.id)
          ? '★'
          : m.kind == null
              ? m.event.missingDateSymbol
              : null;
      if (symbol != null) {
        final tp = TextPainter(
          text: TextSpan(
            text: symbol,
            style: TextStyle(
              color: (symbol == '★' ? favoriteStarColor : Colors.white)
                  .withValues(alpha: alpha),
              fontSize: markerSize * 0.72,
              shadows: symbol == '★'
                  ? const [Shadow(color: Color(0xFF5D4037), blurRadius: 2)]
                  : null,
              height: 1,
              fontWeight: FontWeight.w600,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          pos - Offset(tp.width / 2, tp.height / 2),
        );
      }
    }

    // 패널 테두리
    canvas.drawRect(
      rect.deflate(0.75),
      Paint()
        ..color = const Color(0xFF1E7A46)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_RadarPainter old) =>
      old.sweepAngle != sweepAngle ||
      old.markers != markers ||
      old.selected != selected ||
      old.plotRect != plotRect ||
      old.rings != rings;
}
