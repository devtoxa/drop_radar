import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show ByteData;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/services.dart' show FontLoader, SystemNavigator;
import 'package:material_ui/material_ui.dart';

import 'exit_app.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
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

/// DB admin_users 목록을 불러온 뒤에는 그 목록이 기준이다.
/// 테이블 적용 전에는 기존 관리자 이메일로 동작한다.
final Set<String> dbAdminEmails = {};
bool adminListLoaded = false;
final ValueNotifier<int> adminVersion = ValueNotifier<int>(0);

bool isAdminEmail(String? email) {
  if (email == null) return false;
  final normalized = email.toLowerCase();
  if (adminListLoaded) return dbAdminEmails.contains(normalized);
  return adminEmails.contains(normalized);
}

Future<void> loadAdminUsers() async {
  if (!supabaseConfigured || debugDisableSupabaseLoads) return;
  try {
    await ensureSupabase();
    if (supabase.auth.currentUser == null) {
      dbAdminEmails.clear();
      adminListLoaded = false;
      adminVersion.value++;
      return;
    }
    final rows = await supabase.from('admin_users').select('email');
    dbAdminEmails
      ..clear()
      ..addAll([
        for (final row in rows as List)
          if (row is Map && row['email'] != null)
            row['email'].toString().toLowerCase(),
      ]);
    adminListLoaded = true;
    adminVersion.value++;
  } catch (_) {
    // admin_users 적용 전이면 기존 관리자 이메일 기준을 유지한다.
  }
}

const supabasePublishableKey = 'sb_publishable_GBqSRLqtw5Wp_6wTE1GFNQ_JZ6Uz0VX';

const rssUrl = 'https://devtoxa.github.io/drop_radar/rss.xml';

/// 전체 아카이브. 아카이브 게시글 전체가 RSS에도 들어가 RSS 총
/// 피드수와 앱 게시글 수가 일치한다(경품명 미확인·비이벤트 판정 포함).
/// 앱은 RSS와 data.json을 합쳐 표시한다.
const archiveUrl = 'https://devtoxa.github.io/drop_radar/data.json';

/// 아카이브 보관·표시 범위: 오늘 기준 지난 365일 ~ 앞으로 365일(-1년~+1년).
/// 타임라인 최대 범위와 맞춘다. 범위 밖은 아카이브 정리 대상이다.
const archiveRangeDays = 365;

bool get supabaseConfigured =>
    !supabaseUrl.startsWith('YOUR_') &&
    !supabasePublishableKey.startsWith('YOUR_');

bool _supabaseReady = false;

/// 위젯 테스트에서 Supabase 네트워크·자동 갱신 타이머를 만들지 않게 끈다.
@visibleForTesting
bool debugDisableSupabaseLoads = false;

/// 방문한 이벤트 id. DB 서버에는 저장하지 않고 기기 로컬에만 저장한다.
/// 상세페이지를 열면 기록되고, 목록·즐겨찾기 제목이 희미하게 보인다.
final Set<String> visitedEventIds = {};
final ValueNotifier<int> visitedVersion = ValueNotifier<int>(0);
const _visitedKey = 'visited_event_ids';

Future<void> loadVisitedEventIds() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    visitedEventIds
      ..clear()
      ..addAll(prefs.getStringList(_visitedKey) ?? []);
    visitedVersion.value++;
  } catch (_) {
    // 저장소를 못 읽으면 방문 표시 없이 동작한다.
  }
}

Future<void> markVisitedEventIds(Iterable<String> ids) async {
  final before = visitedEventIds.length;
  visitedEventIds.addAll(ids);
  if (visitedEventIds.length == before) return;
  visitedVersion.value++;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_visitedKey, visitedEventIds.toList());
  } catch (_) {
    // 저장 실패해도 이번 화면에서는 방문 표시를 유지한다.
  }
}

/// 방문한 이벤트 제목 색상 (희미한 연한 회색).
Color? visitedTitleColor(PrizeEvent e) =>
    visitedEventIds.contains(e.id) ? Colors.grey.shade400 : null;

/// 참여함 체크 상태. 로그인 회원별로 Supabase DB
/// (event_participations)에 저장한다. 같은 이벤트 그룹은 함께 체크된다.
final Set<String> participatedEventIds = {};
final ValueNotifier<int> participationVersion = ValueNotifier<int>(0);
const _participatedKey = 'participated_event_ids';

/// 이벤트별 참여 수 (event_id 기준, 개수만). 목록·즐겨찾기 표와
/// 상세페이지가 함께 쓰며, 참여 체크 시 즉시 ±1 반영된다.
Map<String, int> participationCounts = {};
bool participationCountsLoaded = false;
final ValueNotifier<int> participationCountVersion = ValueNotifier<int>(0);

void adjustParticipationCounts(Iterable<String> ids, int delta) {
  if (!participationCountsLoaded) return;
  final counts = {...participationCounts};
  for (final id in ids) {
    final next = (counts[id] ?? 0) + delta;
    counts[id] = next < 0 ? 0 : next;
  }
  participationCounts = counts;
  participationCountVersion.value++;
}

int participationGroupCount(PrizeEvent e, List<PrizeEvent> pool) {
  var total = 0;
  for (final id in favoriteGroupIds(e, pool)) {
    total += participationCounts[id] ?? 0;
  }
  return total;
}

/// 이벤트별 댓글 수 (event_id 기준, 개수만). 목록·즐겨찾기 이벤트명
/// 옆에 (2) 형식으로 표시하고, 0개면 표시하지 않는다.
Map<String, int> commentCounts = {};
final ValueNotifier<int> commentCountVersion = ValueNotifier<int>(0);

void adjustCommentCount(String eventId, int delta) {
  final counts = {...commentCounts};
  final next = (counts[eventId] ?? 0) + delta;
  counts[eventId] = next < 0 ? 0 : next;
  commentCounts = counts;
  commentCountVersion.value++;
}

int commentGroupCount(PrizeEvent e, List<PrizeEvent> pool) {
  var total = 0;
  for (final id in favoriteGroupIds(e, pool)) {
    total += commentCounts[id] ?? 0;
  }
  return total;
}

/// 조회·즐겨찾기·참여·댓글 수 집계 RPC를 불러온다. 개수만 받으며
/// 누가 조회/즐겨찾기/참여했는지는 노출하지 않는다.
Future<
    ({
      Map<String, int> views,
      Map<String, int> favorites,
      Map<String, int> participations,
      Map<String, int> comments,
    })?> loadPopularityCounts() async {
  if (!supabaseConfigured || debugDisableSupabaseLoads) return null;
  await ensureSupabase();
  final rows = await supabase.rpc('event_popularity_counts');
  if (rows is! List) return null;
  final views = <String, int>{};
  final favorites = <String, int>{};
  final participations = <String, int>{};
  final comments = <String, int>{};
  for (final row in rows) {
    if (row is! Map) continue;
    final id = row['event_id']?.toString();
    if (id == null || id.isEmpty) continue;
    views[id] = (row['view_count'] as num?)?.toInt() ?? 0;
    favorites[id] = (row['favorite_count'] as num?)?.toInt() ?? 0;
    participations[id] = (row['participation_count'] as num?)?.toInt() ?? 0;
    // 댓글 수 SQL(13번 섹션) 적용 전에는 comment_count가 없어 0으로 둔다.
    comments[id] = (row['comment_count'] as num?)?.toInt() ?? 0;
  }
  participationCounts = participations;
  participationCountsLoaded = true;
  participationCountVersion.value++;
  commentCounts = comments;
  commentCountVersion.value++;
  return (
    views: views,
    favorites: favorites,
    participations: participations,
    comments: comments,
  );
}

Future<void> loadParticipatedEventIds() async {
  if (!supabaseConfigured || debugDisableSupabaseLoads) return;
  try {
    await ensureSupabase();
    final user = supabase.auth.currentUser;
    if (user == null) {
      participatedEventIds.clear();
      participationVersion.value++;
      return;
    }
    final rows = await supabase
        .from('event_participations')
        .select('event_id')
        .eq('user_id', user.id);
    participatedEventIds
      ..clear()
      ..addAll([
        for (final row in rows as List)
          if (row is Map && row['event_id'] != null) row['event_id'].toString(),
      ]);
    // 예전 기기 로컬 체크가 남아 있으면 DB로 옮긴다.
    try {
      final prefs = await SharedPreferences.getInstance();
      final local = prefs.getStringList(_participatedKey) ?? [];
      final missing =
          local.where((id) => !participatedEventIds.contains(id)).toList();
      if (missing.isNotEmpty) {
        await supabase.from('event_participations').upsert(
          [
            for (final id in missing) {'user_id': user.id, 'event_id': id},
          ],
          onConflict: 'user_id,event_id',
          ignoreDuplicates: true,
        );
        participatedEventIds.addAll(missing);
      }
      if (local.isNotEmpty) await prefs.remove(_participatedKey);
    } catch (_) {}
    participationVersion.value++;
  } catch (_) {
    // 테이블 적용 전이면 체크 없이 동작한다.
  }
}

Future<bool> setParticipatedEventIds(
  Iterable<String> ids,
  bool participated,
) async {
  final idList = ids.toList();
  if (participated) {
    participatedEventIds.addAll(idList);
  } else {
    participatedEventIds.removeAll(idList);
  }
  participationVersion.value++;
  adjustParticipationCounts(idList, participated ? 1 : -1);
  if (debugDisableSupabaseLoads) return true;
  try {
    await ensureSupabase();
    final user = supabase.auth.currentUser;
    if (user == null) throw Exception('로그인이 필요합니다.');
    if (participated) {
      await supabase.from('event_participations').upsert(
        [
          for (final id in idList) {'user_id': user.id, 'event_id': id},
        ],
        onConflict: 'user_id,event_id',
        ignoreDuplicates: true,
      );
    } else {
      await supabase
          .from('event_participations')
          .delete()
          .eq('user_id', user.id)
          .inFilter('event_id', idList);
    }
    return true;
  } catch (_) {
    if (participated) {
      participatedEventIds.removeAll(idList);
    } else {
      participatedEventIds.addAll(idList);
    }
    participationVersion.value++;
    adjustParticipationCounts(idList, participated ? -1 : 1);
    return false;
  }
}

bool isParticipatedEvent(PrizeEvent e, List<PrizeEvent> pool) =>
    favoriteGroupIds(e, pool).any(participatedEventIds.contains);

/// todolist식 참여 체크박스. 같은 이벤트 그룹 전체가 함께 바뀐다.
class ParticipationCheckbox extends StatelessWidget {
  const ParticipationCheckbox({
    super.key,
    required this.event,
    required this.pool,
    this.showLabel = false,
  });

  final PrizeEvent event;
  final List<PrizeEvent> pool;
  final bool showLabel;

  Future<void> _toggle(BuildContext context, bool checked) async {
    if (!debugDisableSupabaseLoads &&
        supabaseConfigured &&
        supabase.auth.currentUser == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('참여 체크는 로그인이 필요합니다.')),
      );
      return;
    }
    final ok = await setParticipatedEventIds(
      favoriteGroupIds(event, pool),
      checked,
    );
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('참여 상태 저장 실패')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: participationVersion,
      builder: (context, _, __) {
        final checked = isParticipatedEvent(event, pool);
        final checkbox = Checkbox(
          value: checked,
          onChanged: (v) => _toggle(context, v ?? false),
        );
        if (!showLabel) {
          return Tooltip(
            message: checked ? '참여함 해제' : '참여함 표시',
            child: checkbox,
          );
        }
        return InkWell(
          onTap: () => _toggle(context, !checked),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              checkbox,
              Text(
                '참여함',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: checked ? const Color(0xFF03C75A) : null,
                  decoration: checked ? TextDecoration.lineThrough : null,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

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

  /// 알려진 날짜가 하나라도 있는지. 타임라인에는 날짜 있는 항목만 넣는다.
  bool get hasAnyDate =>
      startDate != null || endDate != null || announceDate != null;

  /// 누락된 날짜 종류 이름 (시작/마감/발표 중 없는 것).
  List<String> get missingDateLabels => [
        if (startDate == null) '시작',
        if (endDate == null) '마감',
        if (announceDate == null) '발표',
      ];

  bool get hasMissingDate => missingDateLabels.isNotEmpty;

  /// 확인 필요·추적중 별도 섹션 대상: 날짜가 비어 있고 완료 상태가 아님.
  bool get needsAttention => hasMissingDate && status != 'complete';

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
  // 원본 집합을 그대로 반환하면 제자리 변경이 이전 위젯 값까지 바꿔
  // 즐겨찾기 변경 감지(didUpdateWidget)가 동작하지 않는다. 항상 복사본 반환.
  if (favoriteIds.isEmpty) return {...favoriteIds};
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
  // RSS(최신 피드)와 아카이브(data.json 전체)를 함께 읽는다.
  // RSS에서 빠진 지난 이벤트·경품명 미확인 항목도 목록에 보이게
  // 아카이브 항목을 합치되, 같은 guid는 RSS 쪽 정보를 우선한다.
  final results = await Future.wait([
    http.get(Uri.parse(rssUrl)),
    http.get(Uri.parse(archiveUrl)).then<http.Response?>(
          (r) => r,
          onError: (_) => null,
        ),
  ]);
  final res = results[0]!;
  if (res.statusCode != 200) {
    throw Exception('RSS를 불러오지 못했습니다 (${res.statusCode})');
  }
  final rssEvents = parseRssEvents(utf8.decode(res.bodyBytes));
  allFeedIds = {for (final e in rssEvents) e.id};

  var archiveEvents = <PrizeEvent>[];
  final archiveRes = results[1];
  if (archiveRes != null && archiveRes.statusCode == 200) {
    try {
      archiveEvents = parseArchiveEvents(utf8.decode(archiveRes.bodyBytes));
    } catch (_) {
      // 아카이브를 못 읽으면 RSS만으로 동작한다.
      archiveEvents = [];
    }
  }

  final events = mergeArchiveEvents(rssEvents, archiveEvents);
  lastFeedEvents = events;
  return events;
}

/// RSS XML → PrizeEvent 목록. 경품명이 없어도 숨기지 않는다.
List<PrizeEvent> parseRssEvents(String xmlText) {
  final doc = XmlDocument.parse(xmlText);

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

  // 2) JSON 구조 → 모델
  return jsonList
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
      .toList();
}

const _archiveCategoryLabels = {
  'pc-it': 'PC/IT',
  'home-digital': '가전·디지털',
  'life-food': '생활·식품',
  'travel': '여행·숙박',
  'auto': '자동차·모빌리티',
  'culture': '문화·티켓',
  'beauty-fashion': '뷰티·패션',
  'etc': '기타',
};

/// 아카이브(data.json) 전체 → PrizeEvent 목록.
/// 지난 이벤트와 경품명 미확인 항목까지 전부 포함한다.
/// status는 아카이브에 저장하지 않으므로 robots_blocked와
/// 날짜·경품 유무로 앱 표시용 상태를 다시 계산한다.
List<PrizeEvent> parseArchiveEvents(String jsonText) {
  final decoded = jsonDecode(jsonText);
  final items = decoded is Map ? decoded['items'] : decoded;
  if (items is! List) return [];

  String? str(Map item, String key) {
    final v = item[key]?.toString().trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  List<String> strList(Map item, String key) => [
        for (final v in (item[key] as List? ?? const []))
          if (v.toString().trim().isNotEmpty) v.toString().trim(),
      ];

  final events = <PrizeEvent>[];
  for (final raw in items) {
    if (raw is! Map) continue;
    final id = str(raw, 'guid');
    final title = str(raw, 'title');
    if (id == null || title == null) continue;
    final prize = str(raw, 'prize_name') ?? str(raw, 'prize');
    final start = DateTime.tryParse(str(raw, 'start_date') ?? '');
    final end = DateTime.tryParse(str(raw, 'end_date') ?? '');
    final announce = DateTime.tryParse(str(raw, 'announce_date') ?? '');
    final hasPrize = prize != null &&
        !const {'추적중', '직접 확인 필요', '확인 필요', '미정'}.contains(prize);
    final status = raw['robots_blocked'] == true
        ? 'robots_blocked'
        : (start == null || end == null || announce == null || !hasPrize)
            ? 'tracking'
            : 'complete';
    final tags = strList(raw, 'tags');
    final searchTags = strList(raw, 'search_tags');
    final description = [
      if (str(raw, 'description') != null) str(raw, 'description')!,
      if (tags.isNotEmpty) '태그: ${tags.join(', ')}',
      if (searchTags.isNotEmpty) '검색태그: ${searchTags.join(', ')}',
    ].join('\n');
    events.add(
      PrizeEvent(
        id: id,
        title: title,
        link: str(raw, 'url') ?? '',
        category: _archiveCategoryLabels[str(raw, 'category')] ??
            str(raw, 'category') ??
            '기타',
        eventName: str(raw, 'event_name'),
        prizeName: hasPrize ? prize : null,
        startDate: start,
        endDate: end,
        announceDate: announce,
        pubDate: DateTime.tryParse(str(raw, 'first_seen') ?? ''),
        description: description.isEmpty ? null : description,
        status: status,
        mergedIds: strList(raw, 'merged_guids'),
        searchTags: searchTags,
      ),
    );
  }
  return events;
}

/// 오늘 기준 -365일 ~ +365일(-1년~+1년) 표시 범위 안인지 판단한다.
/// 시작·마감·발표 중 하나라도 범위와 겹치면 범위 안이고,
/// 날짜가 없으면 처음 발견일(pubDate)로 판단한다.
bool isInArchiveRange(PrizeEvent e, [DateTime? today]) {
  final now = DateTime.now();
  final t = today ?? DateTime(now.year, now.month, now.day);
  final start = t.subtract(const Duration(days: archiveRangeDays));
  final end = t.add(const Duration(days: archiveRangeDays));
  final dates = [e.startDate, e.endDate, e.announceDate]
      .whereType<DateTime>()
      .map((d) => DateTime(d.year, d.month, d.day))
      .toList();
  if (dates.isNotEmpty) {
    dates.sort();
    return !dates.last.isBefore(start) && !dates.first.isAfter(end);
  }
  if (e.pubDate == null) return true;
  final seen = DateTime(e.pubDate!.year, e.pubDate!.month, e.pubDate!.day);
  return !seen.isBefore(start) && !seen.isAfter(end);
}

/// RSS 항목을 우선하고, RSS에 없는 아카이브 항목을 뒤에 합친다.
/// 표시 단계 중복 제거(같은 링크·이벤트명+상품명+마감일) 후
/// 마감 임박 순으로 정렬한다. 지난 이벤트를 아래로 보내는 정렬은
/// 목록 필터(filterListEvents)가 만료 판정으로 다시 한다.
List<PrizeEvent> mergeArchiveEvents(
  List<PrizeEvent> rssEvents,
  List<PrizeEvent> archiveEvents,
) {
  final rssIds = {for (final e in rssEvents) e.id};
  // 표시 범위는 오늘 기준 -365일 ~ +365일. 범위 밖은 정리 대상이라
  // 앱 목록에도 표시하지 않는다.
  final events = [
    for (final e in rssEvents)
      if (isInArchiveRange(e)) e,
    for (final e in archiveEvents)
      if (!rssIds.contains(e.id) && isInArchiveRange(e)) e,
  ];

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
const expiredColor = Color(0xFF9AA0A6); // 지난 이벤트 회색 (목록·타임라인·즐겨찾기)

/// 지난 이벤트인지: 마감일이 지났거나 피드에서 사라진 경우.
/// 목록·타임라인·즐겨찾기 모두 이 판정으로 회색 표시한다.
bool isPastDate(DateTime? d, [DateTime? today]) {
  if (d == null) return false;
  final now = DateTime.now();
  final t = today ?? DateTime(now.year, now.month, now.day);
  // 오늘 날짜는 지난 날짜가 아니다. 종류 색으로 표시하고 *를 붙인다.
  return DateTime(d.year, d.month, d.day).isBefore(t);
}

/// 오늘 날짜인지 (레이블/상태 칸 안에 * 표시, 회색 표시 안 함).
bool isTodayDate(DateTime? d, [DateTime? today]) {
  if (d == null) return false;
  final now = DateTime.now();
  final t = today ?? DateTime(now.year, now.month, now.day);
  return d.year == t.year && d.month == t.month && d.day == t.day;
}

/// 날짜 점 색상: 지난 날짜만 회색, 오늘·미래는 종류 색.
Color dateDotColor(DateTime date, Color color, [DateTime? today]) =>
    isPastDate(date, today) ? expiredColor : color;

/// 시작·마감·발표 중 하나라도 지난 날짜가 있는지 (목록 행 회색 표시용)
bool hasPastDate(PrizeEvent e, [DateTime? today]) =>
    isPastDate(e.startDate, today) ||
    isPastDate(e.endDate, today) ||
    isPastDate(e.announceDate, today);

bool isExpiredEvent(PrizeEvent e, Set<String> feedIds, [DateTime? today]) {
  // 마감일·발표일이 오늘을 포함해 남아 있으면 만료가 아니다.
  // (마감이 어제여도 발표가 오늘이면 회색 만료로 표시하지 않는다.)
  if (e.endDate != null && !isPastDate(e.endDate, today)) return false;
  if (e.announceDate != null && !isPastDate(e.announceDate, today)) {
    return false;
  }
  if (isPastDate(e.endDate, today)) return true;
  // 알려진 날짜가 전부 지났으면 지난 이벤트다.
  final dates = [e.startDate, e.endDate, e.announceDate].whereType<DateTime>();
  if (dates.isNotEmpty && dates.every((d) => isPastDate(d, today))) {
    return true;
  }
  // 날짜가 없으면 처음 발견한 날(pubDate) + 365일이 지나야 만료다.
  // 아카이브에만 있는 최근 항목(경품명 미확인 등)을 만료로 보지 않는다.
  if (e.pubDate != null) {
    final now = DateTime.now();
    final t = today ?? DateTime(now.year, now.month, now.day);
    final base = DateTime(e.pubDate!.year, e.pubDate!.month, e.pubDate!.day);
    return t.isAfter(base.add(const Duration(days: archiveRangeDays)));
  }
  // 발견일도 없으면 피드에서 사라진 경우만 만료로 본다.
  return !feedIds.contains(e.id);
}

/// 이벤트가 이미 끝난 시점인지 (추적실패 표시 기준).
bool isEventEnded(PrizeEvent e, [DateTime? today]) {
  if (isPastDate(e.endDate, today)) return true;
  final dates = [e.startDate, e.endDate, e.announceDate].whereType<DateTime>();
  return dates.isNotEmpty && dates.every((d) => isPastDate(d, today));
}

/// 지난 이벤트인지 (숨기기 토글 기준). 발표일이 있으면 발표일이 지난
/// 경우만, 없으면 마감일이 지난 경우만 지난 이벤트다. 발표일이 남아
/// 있으면 마감일이 지났어도 숨기지 않는다. 기본값은 지난 이벤트도
/// 보여주는 것이고, 토글을 켜야 숨긴다.
bool isPastEvent(PrizeEvent e, [DateTime? today]) {
  if (e.announceDate != null) return isPastDate(e.announceDate, today);
  if (e.endDate != null) return isPastDate(e.endDate, today);
  return false;
}

/// 지난 이벤트 숨기기 토글 (목록·타임라인·즐겨찾기 공용).
/// 기본값은 꺼짐 = 지난 이벤트도 표시한다.
class HidePastToggle extends StatelessWidget {
  const HidePastToggle({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('지난 이벤트 숨기기', style: TextStyle(fontSize: 13)),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}

/// 지난 이벤트 배지 (목록·즐겨찾기 공용)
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

/// 이벤트명 옆 댓글 수 배지. (2) 형식으로 구분감 있게 표시하고
/// 댓글이 0개면 아무것도 그리지 않는다.
class CommentCountBadge extends StatelessWidget {
  const CommentCountBadge({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: const Color(0xFFE8F0FE),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '($count)',
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: Color(0xFF2F6FED),
        ),
      ),
    );
  }
}

/// 이전/다음 페이징 바. 즐겨찾기·타임라인·댓글 목록 공용.
class PagingBar extends StatelessWidget {
  const PagingBar({
    super.key,
    required this.page,
    required this.totalPages,
    required this.onPageChanged,
  });

  final int page;
  final int totalPages;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextButton.icon(
            onPressed: page <= 0 ? null : () => onPageChanged(page - 1),
            icon: const Icon(Icons.chevron_left, size: 18),
            label: const Text('이전'),
          ),
          const SizedBox(width: 8),
          Text(
            '${page + 1} / $totalPages',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed:
                page >= totalPages - 1 ? null : () => onPageChanged(page + 1),
            icon: const Icon(Icons.chevron_right, size: 18),
            label: const Text('다음'),
          ),
        ],
      ),
    );
  }
}

/// 모바일 너비 여부. 좁은 화면에서는 범례 + 축약 표기로 바꿔
/// 글자가 잘리거나 가로로 넘치지 않게 한다.
bool isCompactWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 520;

/// 사각형 점 마커 (범례·기간 공용)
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

  /// 어두운 배경 위에 올릴 때 밝은 글자로 표시
  final bool dark;

  /// 즐겨찾기 별 표기 설명을 함께 보여준다.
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
  });

  final PrizeEvent event;
  final double fontSize;

  /// 지난 이벤트: 회색 + 취소선으로 표시
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final compact = isCompactWidth(context);
    // 모바일에서도 년도까지 포함한 기존 세 줄 형식을 유지한다.
    Widget line(Color c, String label, DateTime? d) {
      // 오늘 날짜는 dimmed여도 회색으로 만들지 않는다.
      final past = isPastDate(d);
      final isToday = isTodayDate(d);
      final missing = d == null;
      // 이벤트가 끝난 뒤에도 날짜를 못 찾은 줄은 추적실패로 표시한다
      // (추적중/직접 확인 필요 모두 통일, 회색 배경 흰 기호·회색 글자).
      final failed = missing && (dimmed || isEventEnded(event));
      final missingText = failed ? '추적실패' : event.missingDateText;
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 1),
        padding: const EdgeInsets.fromLTRB(5, 2, 4, 2),
        decoration: null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SquareDot(
              color: failed || (!missing && past) ? Colors.grey.shade400 : c,
              size: missing ? 13 : 11,
              symbol: missing
                  ? event.missingDateSymbol
                  : (isToday ? '*' : null),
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
                  fontWeight: missing ? FontWeight.w600 : null,
                  // 아직 안 지난 추적중/직접 확인 필요 줄은 종류 색상,
                  // 지난 날짜 줄과 추적실패 줄만 회색이다.
                  color:
                      failed || (!missing && past) ? Colors.grey.shade500 : c,
                  decoration:
                      past && !missing ? TextDecoration.lineThrough : null,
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

/// 목록 상태 레이블: 시작·마감·발표 사각형 3칸 [][][].
/// 있는 날짜는 종류 색 채움, 추적중은 흰 ?, 확인 필요는 흰 !,
/// 지난 날짜는 회색. 날짜 자체는 상세페이지에서 보여준다.
class PeriodSquares extends StatelessWidget {
  const PeriodSquares({super.key, required this.event, this.dimmed = false});

  final PrizeEvent event;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    Widget cell(Color c, String label, DateTime? d) {
      final missing = d == null;
      // 오늘 날짜는 dimmed여도 회색으로 만들지 않고 칸 안에 *를 표시한다.
      final past = isPastDate(d);
      final isToday = isTodayDate(d);
      final failed = missing && (dimmed || isEventEnded(event));
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SquareDot(
            color: failed || (!missing && past) ? Colors.grey.shade400 : c,
            size: 18,
            symbol: missing
                ? event.missingDateSymbol
                : (isToday ? '*' : null),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              height: 1.1,
              color: failed || (!missing && past) ? Colors.grey.shade500 : c,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        cell(startColor, '시작', event.startDate),
        const SizedBox(width: 6),
        cell(endColor, '마감', event.endDate),
        const SizedBox(width: 6),
        cell(announceColor, '발표', event.announceDate),
      ],
    );
  }
}

/// guid 접두사로 수집 출처를 표시한다 (RSS에 이미 있는 guid만 사용).
String sourceLabelOf(PrizeEvent e) {
  final prefix = e.id.split(':').first;
  return switch (prefix) {
    'bing_news' => '빙 뉴스',
    'google_news' => '구글 뉴스',
    'danawa' => '다나와',
    'compuzone' => '컴퓨존',
    'ppomppu' => '뽐뿌 이벤트게시판',
    'quasarzone' => '퀘이사존',
    _ => '웹 수집',
  };
}

/// 이벤트 게시글 댓글. 지난 이벤트 댓글도 삭제하지 않고 남긴다.
class EventComment {
  const EventComment({
    required this.id,
    required this.eventId,
    required this.userId,
    required this.authorName,
    required this.body,
    required this.createdAt,
    this.eventName,
  });

  final int id;
  final String eventId;
  final String userId;
  final String authorName;
  final String body;
  final DateTime createdAt;
  final String? eventName;

  factory EventComment.fromRow(Map<dynamic, dynamic> row) => EventComment(
        id: (row['id'] as num).toInt(),
        eventId: row['event_id']?.toString() ?? '',
        userId: row['user_id']?.toString() ?? '',
        authorName: row['author_name']?.toString().trim().isNotEmpty == true
            ? row['author_name'].toString().trim()
            : '회원',
        body: row['body']?.toString() ?? '',
        createdAt:
            DateTime.tryParse(row['created_at']?.toString() ?? '')?.toLocal() ??
                DateTime.now(),
        eventName: _commentEventName(row),
      );

  static String? _commentEventName(Map<dynamic, dynamic> row) {
    final event = row['prize_events'];
    if (event is! Map) return null;
    final name = event['event_name']?.toString().trim();
    if (name != null && name.isNotEmpty) return name;
    final title = event['title']?.toString().trim();
    return title == null || title.isEmpty ? null : title;
  }
}

/// 댓글 작성자 표시명. 이메일 전체는 노출하지 않는다.
String commentAuthorName(User user) {
  final meta = user.userMetadata ?? const {};
  for (final key in ['full_name', 'name', 'nickname', 'user_name']) {
    final value = meta[key]?.toString().trim();
    if (value != null && value.isNotEmpty) return value;
  }
  final prefix = (user.email ?? '회원').split('@').first.trim();
  if (prefix.isEmpty) return '회원';
  if (prefix.length <= 2) return '${prefix[0]}*';
  return '${prefix.substring(0, 2)}***';
}

String fmtCommentTime(DateTime d) =>
    '${d.year}.${d.month.toString().padLeft(2, '0')}.'
    '${d.day.toString().padLeft(2, '0')} '
    '${d.hour.toString().padLeft(2, '0')}:'
    '${d.minute.toString().padLeft(2, '0')}';

/// 상세 본문: description에서 위에 이미 표시한 이벤트명·날짜·경품명·
/// 출처·링크 중복 줄을 빼고, 태그·검색태그 등 나머지만 남긴다.
String detailBodyOf(PrizeEvent e) {
  final desc = e.description?.trim() ?? '';
  if (desc.isEmpty) return '';
  const dupPrefixes = ['이벤트명:', '시작일:', '종료일:', '마감일:', '발표일:', '경품명:', '출처:'];
  final kept = <String>[];
  for (final raw in desc.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (dupPrefixes.any(line.startsWith)) continue;
    if (line == e.link.trim()) continue;
    if (line.startsWith('http://') || line.startsWith('https://')) continue;
    kept.add(line);
  }
  return kept.join('\n');
}

/// 게시글 상세페이지: 목록 행을 누르면 바로 원본으로 가지 않고
/// 여기서 날짜·조회수·즐겨찾기 수·처리 과정을 보고,
/// "이벤트 페이지로 이동" 버튼이나 원본 링크를 눌러야 확인 후 원본으로 이동한다.
class EventDetailPage extends StatefulWidget {
  const EventDetailPage({
    super.key,
    required this.event,
    required this.allEvents,
    required this.isFavorite,
    required this.onToggleFavorite,
    this.initialViewCount = 0,
    this.initialFavoriteCount = 0,
    this.initialParticipationCount = 0,
  });

  final PrizeEvent event;
  final List<PrizeEvent> allEvents; // 동일 이벤트 그룹 카운트용
  final bool isFavorite;
  final void Function(PrizeEvent) onToggleFavorite;
  final int initialViewCount;
  final int initialFavoriteCount;
  final int initialParticipationCount;

  @override
  State<EventDetailPage> createState() => _EventDetailPageState();
}

class _EventDetailPageState extends State<EventDetailPage> {
  late bool _isFavorite;
  late int _viewCount;
  late int _favoriteCount;
  late int _participationCount;
  final _commentController = TextEditingController();
  List<EventComment> _comments = [];
  static const _commentPageSize = 5;
  int _commentPage = 0;
  bool _commentsLoading = true;
  bool _commentPosting = false;
  String? _commentsError;
  User? _commentUser;
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    _isFavorite = widget.isFavorite;
    _viewCount = widget.initialViewCount;
    _favoriteCount = widget.initialFavoriteCount;
    _participationCount = widget.initialParticipationCount;
    participationCountVersion.addListener(_syncParticipationCount);
    markVisitedEventIds(favoriteGroupIds(widget.event, widget.allEvents));
    _recordViewAndLoadCounts();
    _loadComments();
    if (supabaseConfigured && !debugDisableSupabaseLoads) {
      _authSub = supabase.auth.onAuthStateChange.listen((state) {
        if (!mounted) return;
        setState(() => _commentUser = state.session?.user);
      });
    }
  }

  void _syncParticipationCount() {
    if (!mounted || !participationCountsLoaded) return;
    setState(() {
      _participationCount =
          participationGroupCount(widget.event, widget.allEvents);
    });
  }

  @override
  void dispose() {
    participationCountVersion.removeListener(_syncParticipationCount);
    _authSub?.cancel();
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _loadComments() async {
    if (!supabaseConfigured || debugDisableSupabaseLoads) {
      if (mounted) setState(() => _commentsLoading = false);
      return;
    }
    if (mounted) {
      setState(() {
        _commentsLoading = true;
        _commentsError = null;
      });
    }
    try {
      await ensureSupabase();
      _commentUser = supabase.auth.currentUser;
      final groupIds = favoriteGroupIds(widget.event, widget.allEvents);
      final rows = await supabase
          .from('event_comments')
          .select('id, event_id, user_id, author_name, body, created_at')
          .inFilter('event_id', groupIds.toList())
          .order('created_at', ascending: true)
          .limit(500);
      if (!mounted) return;
      setState(() {
        _comments = [
          for (final row in rows as List)
            if (row is Map) EventComment.fromRow(row),
        ];
        _commentPage = 0;
        _commentsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _commentsLoading = false;
        _commentsError = '댓글을 불러오지 못했어요. 잠시 후 다시 시도해 주세요.';
      });
    }
  }

  Future<void> _postComment() async {
    final body = _commentController.text.trim();
    if (body.isEmpty || _commentPosting) return;
    if (body.length > 1000) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('댓글은 1000자까지 쓸 수 있어요.')),
      );
      return;
    }
    setState(() => _commentPosting = true);
    try {
      await ensureSupabase();
      final user = supabase.auth.currentUser;
      if (user == null) {
        throw Exception('로그인이 필요합니다.');
      }
      final e = widget.event;
      final cat = await supabase
          .from('event_categories')
          .upsert({'name': e.category}, onConflict: 'name')
          .select('id')
          .single();
      await supabase
          .from('prize_events')
          .upsert(e.toEventRow(cat['id'] as int), onConflict: 'id');
      final row = await supabase
          .from('event_comments')
          .insert({
            'event_id': e.id,
            'user_id': user.id,
            'author_name': commentAuthorName(user),
            'body': body,
          })
          .select('id, event_id, user_id, author_name, body, created_at')
          .single();
      adjustCommentCount(e.id, 1);
      if (!mounted) return;
      setState(() {
        _comments = [..._comments, EventComment.fromRow(row)];
        _commentPage = (_comments.length - 1) ~/ _commentPageSize;
        _commentUser = user;
        _commentsError = null;
      });
      _commentController.clear();
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('댓글 등록 실패: $err')),
      );
    } finally {
      if (mounted) setState(() => _commentPosting = false);
    }
  }

  Future<void> _deleteComment(EventComment comment) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('댓글을 삭제하시겠습니까?'),
        content: Text(
          isAdminEmail(supabase.auth.currentUser?.email)
              ? '관리자 권한으로 댓글을 삭제합니다.'
              : '본인이 쓴 댓글만 삭제할 수 있습니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ensureSupabase();
      final user = supabase.auth.currentUser;
      if (user == null) return;
      final query =
          supabase.from('event_comments').delete().eq('id', comment.id);
      if (isAdminEmail(user.email)) {
        await query;
      } else {
        await query.eq('user_id', user.id);
      }
      adjustCommentCount(comment.eventId, -1);
      if (!mounted) return;
      setState(() {
        _comments = _comments.where((c) => c.id != comment.id).toList();
        final totalPages = _comments.isEmpty
            ? 1
            : ((_comments.length - 1) ~/ _commentPageSize) + 1;
        if (_commentPage >= totalPages) _commentPage = totalPages - 1;
      });
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('댓글 삭제 실패: $err')),
      );
    }
  }

  Widget _commentsSection(BuildContext context) {
    final theme = Theme.of(context);
    final user = debugDisableSupabaseLoads
        ? null
        : (_commentUser ??
            (supabaseConfigured ? supabase.auth.currentUser : null));
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '댓글 ${_comments.length}',
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            if (_commentsLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_commentsError != null) ...[
              Text(
                _commentsError!,
                style: TextStyle(color: Colors.grey.shade700, height: 1.4),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _loadComments,
                child: const Text('다시 불러오기'),
              ),
            ] else if (_comments.isEmpty)
              Text(
                '아직 댓글이 없어요.',
                style: TextStyle(color: Colors.grey.shade600),
              )
            else ...[
              for (var i = _commentPage * _commentPageSize;
                  i < _comments.length &&
                      i < (_commentPage + 1) * _commentPageSize;
                  i++) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                _comments[i].authorName,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                              Text(
                                fmtCommentTime(_comments[i].createdAt),
                                style: TextStyle(
                                  color: Colors.grey.shade500,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          SelectableText(
                            _comments[i].body,
                            style: const TextStyle(fontSize: 14, height: 1.45),
                          ),
                        ],
                      ),
                    ),
                    if (user != null &&
                        (user.id == _comments[i].userId ||
                            isAdminEmail(user.email)))
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 20),
                        tooltip: isAdminEmail(user.email) &&
                                user.id != _comments[i].userId
                            ? '관리자 댓글 삭제'
                            : '내 댓글 삭제',
                        onPressed: () => _deleteComment(_comments[i]),
                      ),
                  ],
                ),
                if (i < _comments.length - 1 &&
                    i < (_commentPage + 1) * _commentPageSize - 1)
                  const Divider(height: 24),
              ],
              if (_comments.length > _commentPageSize)
                PagingBar(
                  page: _commentPage,
                  totalPages: ((_comments.length - 1) ~/ _commentPageSize) + 1,
                  onPageChanged: (page) => setState(() => _commentPage = page),
                ),
            ],
            const SizedBox(height: 18),
            if (user == null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F2F2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text('로그인하면 댓글을 달 수 있어요.'),
              )
            else ...[
              TextField(
                controller: _commentController,
                minLines: 2,
                maxLines: 5,
                maxLength: 1000,
                decoration: const InputDecoration(
                  hintText: '댓글을 입력하세요',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _commentPosting ? null : _postComment,
                  child: Text(_commentPosting ? '등록 중…' : '댓글 등록'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 상세페이지를 열 때 조회 1회를 기록하고 카운트를 다시 집계한다.
  Future<void> _recordViewAndLoadCounts() async {
    if (!supabaseConfigured || debugDisableSupabaseLoads) return;
    try {
      await ensureSupabase();
      await supabase.from('event_views').insert({'event_id': widget.event.id});
      final counts = await loadPopularityCounts();
      if (!mounted || counts == null) return;
      final groupIds = favoriteGroupIds(widget.event, widget.allEvents);
      int sum(Map<String, int> map) =>
          groupIds.fold(0, (total, id) => total + (map[id] ?? 0));
      setState(() {
        _viewCount = sum(counts.views);
        _favoriteCount = sum(counts.favorites);
        _participationCount = sum(counts.participations);
      });
    } catch (_) {
      // 기록·집계 실패가 상세 표시를 막지 않게 조용히 무시한다.
    }
  }

  /// 수집→분석→상태 처리 과정. RSS에 이미 있는 필드
  /// (guid 출처, pubDate, 날짜, 경품명, status)로만 표현한다.
  Widget _processSteps(BuildContext context) {
    final e = widget.event;
    final theme = Theme.of(context);
    final knownDates = [
      if (e.startDate != null) '시작',
      if (e.endDate != null) '마감',
      if (e.announceDate != null) '발표',
    ];
    final missingDates = e.missingDateLabels;
    final analyzed = e.hasActualPrize || knownDates.isNotEmpty;
    final statusText =
        e.status == 'complete' || (e.hasActualPrize && missingDates.isEmpty)
            ? '완료'
            : e.missingDateText;
    final steps = <(String, String, bool)>[
      (
        '수집됨',
        '${sourceLabelOf(e)}${e.pubDate != null ? ' · ${fmtDate(e.pubDate!)} 발견' : ''}',
        true,
      ),
      (
        analyzed ? '분석됨' : '분석 중',
        [
          if (e.hasActualPrize) '경품 확인',
          if (knownDates.isNotEmpty) '${knownDates.join('·')} 날짜 확인',
          if (missingDates.isNotEmpty) '${missingDates.join('·')} 날짜 미확인',
          if (!e.hasActualPrize && knownDates.isEmpty) '날짜·경품 확인 중',
        ].join(' · '),
        analyzed,
      ),
      ('상태', statusText, statusText == '완료'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '처리 과정',
          style:
              theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < steps.length; i++) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                steps[i].$3 ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 18,
                color: steps[i].$3
                    ? const Color(0xFF03C75A)
                    : Colors.grey.shade400,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${steps[i].$1}  ',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(
                        text: steps[i].$2,
                        style: TextStyle(color: Colors.grey.shade700),
                      ),
                    ],
                  ),
                  style: const TextStyle(fontSize: 13.5, height: 1.35),
                ),
              ),
            ],
          ),
          if (i < steps.length - 1)
            Padding(
              padding: const EdgeInsets.only(left: 8.5, top: 2, bottom: 2),
              child: Container(
                width: 1.5,
                height: 12,
                color: Colors.grey.shade300,
              ),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final theme = Theme.of(context);
    final name = e.displayName;
    return Scaffold(
      appBar: AppBar(title: const Text('상세')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              name,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.bold,
                                height: 1.3,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                              _isFavorite ? Icons.star : Icons.star_border,
                              color:
                                  _isFavorite ? favoriteStarColor : Colors.grey,
                              size: 28,
                            ),
                            tooltip: _isFavorite ? '즐겨찾기 해제' : '즐겨찾기 추가',
                            onPressed: () {
                              final loggedIn = debugDisableSupabaseLoads ||
                                  (supabaseConfigured &&
                                      supabase.auth.currentUser != null);
                              widget.onToggleFavorite(e);
                              if (!loggedIn) return;
                              // 그룹 guid 수만큼 즐겨찾기 수가 즉시 바뀐다.
                              final groupSize =
                                  favoriteGroupIds(e, widget.allEvents).length;
                              setState(() {
                                _favoriteCount +=
                                    _isFavorite ? -groupSize : groupSize;
                                if (_favoriteCount < 0) _favoriteCount = 0;
                                _isFavorite = !_isFavorite;
                              });
                            },
                          ),
                        ],
                      ),
                      if (e.hasActualPrize && e.prizeName!.trim() != name) ...[
                        const SizedBox(height: 6),
                        Text(
                          '경품: ${e.prizeName!.trim()}',
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.35,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // 지난 이벤트도 상세·댓글은 그대로 남고 만료만 표시한다.
                          if (isExpiredEvent(e, allFeedIds))
                            const ExpiredBadge(),
                          Text(
                            e.category,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          Text(
                            '조회 $_viewCount',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          Text(
                            '참여 $_participationCount',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          Text(
                            '즐겨찾기 $_favoriteCount',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ParticipationCheckbox(
                        event: e,
                        pool: widget.allEvents,
                        showLabel: true,
                      ),
                      const Divider(height: 28),
                      Text(
                        '기간',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      PeriodLines(event: e, fontSize: 14.5),
                      if (detailBodyOf(e).isNotEmpty) ...[
                        const Divider(height: 28),
                        Text(
                          detailBodyOf(e),
                          style: const TextStyle(fontSize: 14, height: 1.5),
                        ),
                      ],
                      const Divider(height: 28),
                      _processSteps(context),
                      const Divider(height: 28),
                      Text(
                        '출처',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '수집 출처: ${sourceLabelOf(e)}',
                        style: const TextStyle(fontSize: 13.5, height: 1.35),
                      ),
                      const SizedBox(height: 4),
                      // RSS에는 원본 링크 하나만 있어 수집 대상 페이지와
                      // 실제 이벤트 페이지를 구분할 수 없다. 원본 링크
                      // 하나로 표시하고 이동 버튼도 이 링크로 간다.
                      // 링크 텍스트를 눌러도 이동 버튼과 같은 확인을 거친다.
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => openEventLink(context, e),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                const TextSpan(text: '원본 링크: '),
                                TextSpan(
                                  text: e.link,
                                  style: const TextStyle(
                                    color: Color(0xFF1565C0),
                                    decoration: TextDecoration.underline,
                                    decorationColor: Color(0xFF1565C0),
                                  ),
                                ),
                              ],
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.4,
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 22),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () => openEventLink(context, e),
                          icon: const Icon(Icons.open_in_new, size: 18),
                          label: const Text('이벤트 페이지로 이동'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _commentsSection(context),
            ],
          ),
        ),
      ),
    );
  }
}

/// 내 댓글 관리 / 관리자 댓글 관리.
/// 일반 회원은 본인 댓글만, 관리자는 모든 댓글을 보고 삭제할 수 있다.
class CommentManagePage extends StatefulWidget {
  const CommentManagePage({
    super.key,
    required this.allEvents,
    required this.favoriteIds,
    required this.onToggleFavorite,
    this.adminMode = false,
  });

  final List<PrizeEvent> allEvents;
  final Set<String> favoriteIds;
  final void Function(PrizeEvent) onToggleFavorite;
  final bool adminMode;

  @override
  State<CommentManagePage> createState() => _CommentManagePageState();
}

class _CommentManagePageState extends State<CommentManagePage> {
  static const _pageSize = 5;
  int _page = 0;
  List<EventComment> _comments = [];
  Map<String, PrizeEvent> _eventsById = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!supabaseConfigured || debugDisableSupabaseLoads) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await ensureSupabase();
      final user = supabase.auth.currentUser;
      if (user == null) throw Exception('로그인이 필요합니다.');
      if (widget.adminMode && !isAdminEmail(user.email)) {
        throw Exception('관리자만 접근할 수 있습니다.');
      }
      var query = supabase.from('event_comments').select(
            'id, event_id, user_id, author_name, body, created_at, '
            'prize_events(*, event_categories(name))',
          );
      if (!widget.adminMode) query = query.eq('user_id', user.id);
      final rows = await query.order('created_at', ascending: false).limit(500);
      if (!mounted) return;
      final comments = <EventComment>[];
      final eventsById = <String, PrizeEvent>{
        for (final e in widget.allEvents) e.id: e,
      };
      for (final row in rows as List) {
        if (row is! Map) continue;
        comments.add(EventComment.fromRow(row));
        final eventRow = row['prize_events'];
        if (eventRow is Map) {
          final event = PrizeEvent.fromEventRow(
            Map<String, dynamic>.from(eventRow),
          );
          eventsById[event.id] = event;
        }
      }
      setState(() {
        _comments = comments;
        _eventsById = eventsById;
        _loading = false;
        _page = 0;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '댓글을 불러오지 못했어요: $err';
      });
    }
  }

  Future<void> _delete(EventComment comment) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('댓글을 삭제하시겠습니까?'),
        content: Text(
          widget.adminMode ? '관리자 권한으로 댓글을 삭제합니다.' : '본인이 쓴 댓글을 삭제합니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ensureSupabase();
      final user = supabase.auth.currentUser;
      if (user == null) return;
      final query =
          supabase.from('event_comments').delete().eq('id', comment.id);
      if (widget.adminMode && isAdminEmail(user.email)) {
        await query;
      } else {
        await query.eq('user_id', user.id);
      }
      if (!mounted) return;
      setState(() {
        _comments = _comments.where((c) => c.id != comment.id).toList();
        if (_page >= _totalPages) _page = _totalPages - 1;
      });
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('댓글 삭제 실패: $err')),
      );
    }
  }

  int get _totalPages =>
      _comments.isEmpty ? 1 : ((_comments.length - 1) ~/ _pageSize) + 1;

  List<EventComment> get _pageItems {
    final start = _page * _pageSize;
    if (start >= _comments.length) return const [];
    final end = start + _pageSize;
    return _comments.sublist(
        start, end > _comments.length ? _comments.length : end);
  }

  Widget _pagingBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextButton.icon(
            onPressed: _page <= 0 ? null : () => setState(() => _page--),
            icon: const Icon(Icons.chevron_left, size: 18),
            label: const Text('이전'),
          ),
          const SizedBox(width: 8),
          Text('${_page + 1} / $_totalPages',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed:
                _page >= _totalPages - 1 ? null : () => setState(() => _page++),
            icon: const Icon(Icons.chevron_right, size: 18),
            label: const Text('다음'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.adminMode ? '댓글 관리' : '내 댓글 관리'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '새로고침',
            onPressed: _load,
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: _load,
                            child: const Text('다시 불러오기'),
                          ),
                        ],
                      ),
                    )
                  : _comments.isEmpty
                      ? Center(
                          child: Text(
                            widget.adminMode ? '아직 댓글이 없어요.' : '작성한 댓글이 없어요.',
                          ),
                        )
                      : Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  '전체 ${_comments.length}건 · 페이지당 $_pageSize개',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: ListView.separated(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 8, 16, 16),
                                itemCount: _pageItems.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 10),
                                itemBuilder: (context, i) {
                                  final comment = _pageItems[i];
                                  final event = _eventsById[comment.eventId];
                                  return Card(
                                    margin: EdgeInsets.zero,
                                    child: ListTile(
                                      contentPadding: const EdgeInsets.fromLTRB(
                                          16, 10, 8, 10),
                                      title: Text(
                                        comment.eventName ?? '이벤트 게시글',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          height: 1.35,
                                        ),
                                      ),
                                      subtitle: Padding(
                                        padding: const EdgeInsets.only(top: 6),
                                        child: Text(
                                          '${widget.adminMode ? '${comment.authorName} · ' : ''}'
                                          '${fmtCommentTime(comment.createdAt)}\n'
                                          '${comment.body}',
                                          style: const TextStyle(height: 1.45),
                                        ),
                                      ),
                                      trailing: IconButton(
                                        icon: const Icon(Icons.delete_outline),
                                        tooltip: '댓글 삭제',
                                        onPressed: () => _delete(comment),
                                      ),
                                      onTap: event == null
                                          ? null
                                          : () => Navigator.push(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (_) =>
                                                      EventDetailPage(
                                                    event: event,
                                                    allEvents: widget.allEvents,
                                                    isFavorite:
                                                        favoriteGroupIds(
                                                      event,
                                                      widget.allEvents,
                                                    ).any(
                                                      widget
                                                          .favoriteIds.contains,
                                                    ),
                                                    onToggleFavorite:
                                                        widget.onToggleFavorite,
                                                  ),
                                                ),
                                              ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            _pagingBar(),
                          ],
                        ),
        ),
      ),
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

/// 목록 공용 필터: 카테고리 칩 + "즐겨찾기만" 토글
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

  /// 어두운 배경 위에 올릴 때의 색상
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
/// 목록 행·카드·검색 결과가 모두 이 함수를 거친다.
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
  int _tab = 0; // 0: 목록 1: 타임라인 2: 즐겨찾기
  int _resetCounter = 0;
  bool _exited = false;
  late Future<List<PrizeEvent>> _eventsFuture;
  Set<String> _favoriteIds = {};
  List<PrizeEvent> _favoriteEvents = []; // 피드에서 사라진 만료 즐겨찾기 포함
  User? _user;
  // 목록 탭 전용 검색 상태. 타임라인은 목록 검색과 무관하게 동작한다.
  List<PrizeEvent> _loadedEvents = [];
  String _query = '';
  String? _category;
  bool _favoritesOnly = false;
  Map<String, dynamic>? _pendingDelegation;

  @override
  void initState() {
    super.initState();
    _eventsFuture = _loadEvents();
    loadVisitedEventIds();
    loadParticipatedEventIds();
    if (supabaseConfigured) {
      // 방문수 집계: 시각만 기록한다(개인 식별 정보 없음).
      // 테이블이 아직 없으면 조용히 무시한다.
      supabase.from('app_visits').insert({}).then((_) {}, onError: (_) {});
      _user = supabase.auth.currentUser;
      loadAdminUsers().then((_) {
        if (mounted) setState(() {});
      });
      _loadPendingDelegation();
      supabase.auth.onAuthStateChange.listen((state) {
        if (!mounted) return;
        setState(() {
          _user = state.session?.user;
          // 즐겨찾기 탭은 로그인 상태에서만 보이므로,
          // 로그아웃하면 목록 메인으로 돌아간다.
          if (_user == null && _tab == 2) _tab = 0;
          if (_user == null) {
            _favoritesOnly = false;
          }
        });
        loadAdminUsers().then((_) {
          if (mounted) setState(() {});
        });
        _loadPendingDelegation();
        loadParticipatedEventIds();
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

  /// 왼쪽 위 로고+제목을 누르면 랜딩 페이지로 돌아간다.
  void _goHome() {
    launchUrl(
      Uri.parse('https://devtoxa.github.io/drop_radar/'),
      webOnlyWindowName: '_self',
    );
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

  Future<List<PrizeEvent>> _loadEvents() async {
    final events = await fetchEvents();
    if (mounted) setState(() => _loadedEvents = events);
    return events;
  }

  Future<void> _loadPendingDelegation() async {
    if (!supabaseConfigured || debugDisableSupabaseLoads || _user == null) {
      if (mounted) setState(() => _pendingDelegation = null);
      return;
    }
    try {
      await ensureSupabase();
      final rows = await supabase
          .from('admin_delegations')
          .select('id, from_email, to_email, status, created_at')
          .eq('status', 'pending')
          .order('created_at', ascending: false)
          .limit(1);
      if (!mounted) return;
      final mine = [
        for (final row in rows as List)
          if (row is Map &&
              row['to_email']?.toString().toLowerCase() ==
                  _user!.email?.toLowerCase())
            Map<String, dynamic>.from(row),
      ];
      setState(() => _pendingDelegation = mine.isEmpty ? null : mine.first);
    } catch (_) {
      // 위임 테이블 적용 전이면 표시하지 않는다.
    }
  }

  Future<void> _acceptDelegation() async {
    final pending = _pendingDelegation;
    if (pending == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('관리자 위임을 수락하시겠습니까?'),
        content: Text(
          '${pending['from_email']} 관리자가 ${_user?.email} 계정으로 '
          '관리자 권한을 위임했습니다. 수락하면 관리자 권한이 넘어옵니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('수락'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ensureSupabase();
      await supabase.rpc(
        'accept_admin_delegation',
        params: {'p_id': pending['id']},
      );
      await loadAdminUsers();
      await _loadPendingDelegation();
      if (!mounted) return;
      setState(() {});
      _snack('관리자 위임을 수락했어요.');
    } catch (err) {
      _snack('위임 수락 실패: $err');
    }
  }

  /// 회원 탈퇴: 본인 즐겨찾기 데이터를 삭제하고 로그아웃한다.
  /// Supabase Auth 계정 자체 삭제는 publishable key만으로 할 수 없어
  /// (관리자 권한 필요) 계정은 남고, 다시 로그인하면 빈 상태로 시작한다.
  Future<void> _confirmWithdraw() async {
    final user = _user;
    if (user == null) return;
    if (isAdminEmail(user.email)) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('회원 탈퇴 안내'),
          content: const Text('관리자는 다른 관리자에게 위임한 뒤 탈퇴할 수 있습니다.'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('확인'),
            ),
          ],
        ),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('회원 탈퇴하시겠습니까?'),
        content: const Text(
          '즐겨찾기한 이벤트가 모두 삭제되고 로그아웃됩니다. '
          '삭제한 즐겨찾기는 되돌릴 수 없습니다.\n\n'
          '로그인 계정 자체는 앱에서 삭제할 수 없어 남아 있으며, '
          '다시 로그인하면 즐겨찾기가 비어 있는 상태로 시작합니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('탈퇴'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ensureSupabase();
      await supabase.from('prize_favorites').delete().eq('user_id', user.id);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('read_notification_keys');
      await prefs.remove('visited_event_ids');
      visitedEventIds.clear();
      visitedVersion.value++;
      await supabase.auth.signOut();
      _snack('탈퇴 처리됐어요. 즐겨찾기가 삭제되고 로그아웃됐습니다.');
    } catch (err) {
      _snack('탈퇴 처리 실패: $err');
    }
  }

  Future<void> _refresh() async {
    setState(() => _eventsFuture = _loadEvents());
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
        // 제자리 변경 대신 새 집합으로 교체해 자식 위젯이 변경을 감지하게 한다.
        _favoriteIds = {..._favoriteIds};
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
                  setState(() => _tab = 2);
                }
              } else if (v == 'my-comments' || v == 'admin-comments') {
                final pool = [..._loadedEvents, ..._favoriteEvents];
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CommentManagePage(
                      allEvents: pool,
                      favoriteIds: expandFavoriteIds(_favoriteIds, pool),
                      onToggleFavorite: _toggleFavorite,
                      adminMode: v == 'admin-comments',
                    ),
                  ),
                );
              } else if (v == 'accept-delegation') {
                await _acceptDelegation();
              } else if (v == 'admin') {
                await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AdminPage()),
                );
              } else if (v == 'logout') {
                await supabase.auth.signOut();
              } else if (v == 'withdraw') {
                await _confirmWithdraw();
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
              if (_user != null)
                PopupMenuItem(
                  // 관리자는 전체 댓글 관리, 일반 회원은 내 댓글 관리 하나만 보인다.
                  value: isAdminEmail(_user?.email)
                      ? 'admin-comments'
                      : 'my-comments',
                  child: Row(
                    children: [
                      Icon(
                        isAdminEmail(_user?.email)
                            ? Icons.forum_outlined
                            : Icons.comment_outlined,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(isAdminEmail(_user?.email) ? '댓글 관리' : '내 댓글 관리'),
                    ],
                  ),
                ),
              if (_pendingDelegation != null)
                const PopupMenuItem(
                  value: 'accept-delegation',
                  child: Row(
                    children: [
                      Icon(Icons.admin_panel_settings, size: 18),
                      SizedBox(width: 8),
                      Text('관리자 위임 수락'),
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
              if (_user != null)
                const PopupMenuItem(
                  value: 'withdraw',
                  child: Row(
                    children: [
                      Icon(Icons.person_remove_outlined,
                          size: 18, color: Colors.red),
                      SizedBox(width: 8),
                      Text('회원 탈퇴', style: TextStyle(color: Colors.red)),
                    ],
                  ),
                ),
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
          // events는 RSS+아카이브 전체다. 만료 판정용 feedIds는
          // RSS 피드에 실제로 있는 guid(allFeedIds)만 쓴다.
          final loadedIds = events.map((e) => e.id).toSet();
          final feedIds = allFeedIds;
          // 목록 즐겨찾기 필터에서 만료된 즐겨찾기도 보이게 병합
          // (피드에 있는 이벤트는 피드 쪽 정보를 우선)
          // 동일 이벤트는 대표 하나만, 즐겨찾기는 그룹 전체로 확장해
          // 어느 guid로 즐겨찾기했든 같은 이벤트 전체가 별로 보이게 한다.
          final searchEvents = dedupeSameEvents(
            [
              ...events,
              for (final e in _favoriteEvents)
                if (!loadedIds.contains(e.id)) e,
            ],
            [...events, ..._favoriteEvents],
          );
          final expandedFavoriteIds = expandFavoriteIds(_favoriteIds, [
            ...events,
            ..._favoriteEvents,
          ]);
          final listFiltered = filterListEvents(
            events: searchEvents,
            feedIds: feedIds,
            favoriteIds: expandedFavoriteIds,
            query: _query,
            category: _category,
            favoritesOnly: _favoritesOnly,
          );
          return IndexedStack(
            index: _tab,
            children: [
              SearchView(
                key: ValueKey('search-$_resetCounter'),
                events: searchEvents,
                filteredEvents: listFiltered.filtered,
                isSimilar: listFiltered.isSimilar,
                recommendations: listFiltered.recommendations,
                query: _query,
                category: _category,
                favoritesOnly: _favoritesOnly,
                onQueryChanged: (q) => setState(() => _query = q),
                onCategoryChanged: (c) => setState(() => _category = c),
                onFavoritesOnlyChanged: (v) =>
                    setState(() => _favoritesOnly = v),
                feedIds: feedIds,
                favoriteIds: expandedFavoriteIds,
                isLoggedIn: _user != null,
                onToggleFavorite: _toggleFavorite,
                onRefresh: _refresh,
                onLogin: _showAuthDialog,
              ),
              TimelineView(
                key: ValueKey('timeline-$_resetCounter'),
                // 목록 검색과 무관하게 전체 이벤트를 받고,
                // 타임라인 안에서 즐겨찾기만 골라 표시한다.
                events: searchEvents,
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
        selectedIndex: _user == null && _tab == 2 ? 0 : _tab,
        onDestinationSelected: (i) {
          // 비로그인에서 즐겨찾기 탭을 누르면 로그인 안내를 띄운다.
          if (i == 2 && _user == null) {
            _showAuthDialog(
              notice: '즐겨찾기는 로그인이 필요합니다. '
                  '로그인하면 즐겨찾기 탭과 필터를 사용할 수 있어요.',
            );
            return;
          }
          setState(() => _tab = i);
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.list),
            selectedIcon: Icon(Icons.list),
            label: '목록',
          ),
          const NavigationDestination(
            icon: Icon(Icons.timeline_outlined),
            selectedIcon: Icon(Icons.timeline),
            label: '타임라인',
          ),
          // 즐겨찾기 탭은 비로그인에서 희미하게, 로그인하면 선명하게.
          NavigationDestination(
            icon: Icon(
              Icons.star_border,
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

/// 목록 탭 전용 검색·필터 결과. 타임라인에는 반영되지 않는다.
({List<PrizeEvent> filtered, bool isSimilar, List<PrizeEvent> recommendations})
    filterListEvents({
  required List<PrizeEvent> events,
  required Set<String> feedIds,
  required Set<String> favoriteIds,
  required String query,
  required String? category,
  required bool favoritesOnly,
}) {
  final q = query.trim();
  final base = events.where((e) {
    // 아카이브 전체를 표시한다. 경품명 미확인·지난 이벤트도 숨기지 않고
    // 지난 이벤트는 회색·취소선·만료 배지로 구분한다.
    if (category != null && e.category != category) return false;
    if (favoritesOnly && !favoriteIds.contains(e.id)) return false;
    return true;
  }).toList();
  final searchResults =
      q.isEmpty ? const <SearchResult>[] : semanticSearch(base, q);
  final exactResults = searchResults.where((r) => r.exact).toList();
  final similarResults = searchResults.where((r) => !r.exact).toList();
  final filterActive = category != null || favoritesOnly;
  final isSimilar = q.isNotEmpty &&
      exactResults.isEmpty &&
      similarResults.isNotEmpty &&
      !filterActive;
  List<PrizeEvent> ordered(List<SearchResult> rs) {
    final resultEvents = rs.map((r) => r.event).toList();
    return [
      ...resultEvents.where((e) => !isExpiredEvent(e, feedIds)),
      ...resultEvents.where((e) => isExpiredEvent(e, feedIds)),
    ];
  }

  final filtered = q.isEmpty
      ? (base
        ..sort((a, b) {
          final ae = isExpiredEvent(a, feedIds);
          final be = isExpiredEvent(b, feedIds);
          if (ae != be) return ae ? 1 : -1;
          return compareByEnd(a, b);
        }))
      : exactResults.isNotEmpty
          ? ordered(exactResults)
          : isSimilar
              ? ordered(similarResults)
              : const <PrizeEvent>[];
  final recommendations =
      (q.isNotEmpty && filtered.isEmpty && category == null && !favoritesOnly)
          ? (events
                  .where((e) => e.hasActualPrize && !isExpiredEvent(e, feedIds))
                  .toList()
                ..sort(compareByEnd))
              .take(8)
              .toList()
          : const <PrizeEvent>[];
  return (
    filtered: filtered,
    isSimilar: isSimilar,
    recommendations: recommendations,
  );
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
  /// false면 동의어·유사도로 걸린 비슷한 결과다.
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

/// 한글 자모 추출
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
          // 흰 배경 검색창에서는 검은 커서로 대비를 준다.
          cursorColor: const Color(0xFF0F0F0F),
          textInputAction: TextInputAction.search,
          style: const TextStyle(fontSize: 15),
          decoration: InputDecoration(
            hintText: hintText,
            prefixIcon: const Icon(Icons.search, size: 20),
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
                const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          ),
          onSubmitted: (v) => onSubmitted(v.trim()),
        ),
      ),
    );
  }
}

/// 탭 안 검색: 기존 semanticSearch를 재사용한다.
/// 정확히 일치하는 결과가 있으면 그것만, 없으면 비슷한 결과를 준다.
({List<PrizeEvent> results, bool isSimilar}) searchWithin(
  List<PrizeEvent> base,
  String query,
) {
  final q = query.trim();
  if (q.isEmpty) return (results: base, isSimilar: false);
  final found = semanticSearch(base, q);
  final exact = found.where((r) => r.exact).toList();
  if (exact.isNotEmpty) {
    return (results: exact.map((r) => r.event).toList(), isSimilar: false);
  }
  return (
    results: found.map((r) => r.event).toList(),
    isSimilar: found.isNotEmpty
  );
}

/// 즐겨찾기·타임라인 탭 검색 바. 타이핑 중에는 목록이 바뀌지 않고
/// 엔터나 검색 버튼을 눌렀을 때만 onSubmitted가 불린다.
class TabSearchBar extends StatelessWidget {
  const TabSearchBar({
    super.key,
    required this.controller,
    required this.query,
    required this.resultCount,
    required this.isSimilar,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final String query;
  final int resultCount;
  final bool isSimilar;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    final compact = isCompactWidth(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 9999 : 430),
              child: Row(
                children: [
                  Expanded(
                    child: SearchField(
                      controller: controller,
                      hintText: '상품명·이벤트·카테고리 검색',
                      onSubmitted: onSubmitted,
                      onCleared: () => onSubmitted(''),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => onSubmitted(controller.text.trim()),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF0F0F0F),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    child: const Text('검색',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ),
          ),
          if (query.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    resultCount == 0
                        ? '"$query" 검색 결과가 0건이에요.'
                        : isSimilar
                            ? '"$query"와 정확히 일치하는 결과가 없어 비슷한 검색 결과 $resultCount건을 보여줘요.'
                            : '"$query" 관련 $resultCount건 · 관련도 순',
                    style:
                        TextStyle(fontSize: 13.5, color: Colors.grey.shade600),
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    controller.clear();
                    onSubmitted('');
                  },
                  icon: const Icon(Icons.close, size: 16),
                  label: const Text('검색 지우기'),
                ),
              ],
            ),
          ],
        ],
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

  /// 차단/수집 제외 소스: 토글 불가. 전체 토글을 켜도 켜지지 않는다.
  static const _blockedSources = {
    'google_news': '수집 제외됨',
    'quasarzone': '403 차단 확인됨',
  };
  static const _blockedChips = {
    'google_news': '수집 제외',
    'quasarzone': '차단됨',
  };
  final Map<String, bool> _values = {
    'bot_enabled': true,
    'source_google_news_enabled': false,
    'source_bing_news_enabled': true,
    'source_ppomppu_enabled': true,
    'source_danawa_enabled': true,
    'source_compuzone_enabled': false,
    'source_quasarzone_enabled': false,
  };
  bool _loading = true;
  String? _error;
  int? _memberCount;
  int? _visitToday;
  int? _visitTotal;
  String? _statsError;
  final _delegateEmailController = TextEditingController();
  List<Map<String, dynamic>> _delegations = [];
  bool _delegating = false;

  @override
  void dispose() {
    _delegateEmailController.dispose();
    super.dispose();
  }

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
    try {
      final members = await supabase.rpc('admin_member_count');
      _memberCount = (members as num).toInt();
      final visits = await supabase.rpc('admin_visit_stats');
      final row = (visits as List).first as Map;
      _visitToday = (row['today_count'] as num).toInt();
      _visitTotal = (row['total_count'] as num).toInt();
    } catch (e) {
      _statsError = '통계를 읽지 못했습니다. flutter/supabase.sql의 '
          '관리자 통계 부분을 Supabase SQL Editor에서 실행했는지 확인하세요.';
    }
    await _loadDelegations();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadDelegations() async {
    try {
      final rows = await supabase
          .from('admin_delegations')
          .select('id, from_email, to_email, status, created_at')
          .eq('status', 'pending')
          .order('created_at', ascending: false);
      _delegations = [
        for (final row in rows as List)
          if (row is Map) Map<String, dynamic>.from(row),
      ];
    } catch (_) {
      _delegations = [];
    }
  }

  Future<void> _delegateAdmin() async {
    final email = _delegateEmailController.text.trim().toLowerCase();
    if (!email.contains('@') || _delegating) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('위임받을 회원 이메일을 입력해 주세요.')),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('관리자를 위임하시겠습니까?'),
        content: Text(
          '$email 주소로 인증 메일을 보냅니다. 그 계정으로 로그인해 '
          '인증을 마치고 위임을 수락해야 관리자 권한이 넘어가며, '
          '수락 후 본인은 관리자에서 빠집니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('인증 메일 보내기'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _delegating = true);
    try {
      await supabase.rpc(
        'create_admin_delegation',
        params: {'p_to_email': email},
      );
      await supabase.auth.signInWithOtp(
        email: email,
        emailRedirectTo: kIsWeb
            ? Uri.base.toString()
            : 'https://devtoxa.github.io/drop_radar/app/',
      );
      _delegateEmailController.clear();
      await _loadDelegations();
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('위임 대기 상태입니다. 인증 메일을 보냈어요.'),
        ),
      );
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('위임 실패: $err')),
      );
    } finally {
      if (mounted) setState(() => _delegating = false);
    }
  }

  Future<void> _cancelDelegation(Map<String, dynamic> delegation) async {
    try {
      await supabase.rpc(
        'cancel_admin_delegation',
        params: {'p_id': delegation['id']},
      );
      await _loadDelegations();
      if (mounted) setState(() {});
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('위임 취소 실패: $err')),
      );
    }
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
                            label: Text(_blockedChips[e.key] ?? '차단됨'),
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
                        : (v) => _toggleSource('source_${e.key}_enabled', v),
                  ),
                const Divider(),
                const ListTile(
                  title: Text('통계'),
                  subtitle: Text('회원수와 방문수(오늘/전체)입니다. '
                      '방문수는 집계 시작 시점부터 셉니다.'),
                ),
                if (_statsError != null)
                  Card(
                    color: const Color(0xFFFFF8E1),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_statsError!),
                    ),
                  )
                else ...[
                  ListTile(
                    leading: const Icon(Icons.people),
                    title: const Text('회원수'),
                    trailing: Text('${_memberCount ?? '-'}명'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.visibility),
                    title: const Text('방문수 (오늘 / 전체)'),
                    trailing:
                        Text('${_visitToday ?? '-'} / ${_visitTotal ?? '-'}'),
                  ),
                ],
                const Divider(),
                const ListTile(
                  title: Text('관리자 위임하기'),
                  subtitle: Text(
                    '위임받을 이메일로 인증 메일을 보냅니다. 그 계정으로 '
                    '로그인해 인증을 마치고 수락해야 권한이 넘어갑니다. '
                    '인증 전에는 위임 대기 상태로 표시됩니다.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _delegateEmailController,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(
                            labelText: '위임받을 회원 이메일',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _delegating ? null : _delegateAdmin,
                        child: Text(_delegating ? '보내는 중…' : '위임하기'),
                      ),
                    ],
                  ),
                ),
                for (final delegation in _delegations)
                  ListTile(
                    leading: const Icon(Icons.hourglass_top),
                    title: Text('${delegation['to_email']}'),
                    subtitle: const Text('위임 대기 · 이메일 인증 후 수락 필요'),
                    trailing: TextButton(
                      onPressed: () => _cancelDelegation(delegation),
                      child: const Text('취소'),
                    ),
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
                  '목록·상세·즐겨찾기 범례는 같은 체계입니다. 시작(초록)·마감(빨강)·발표(파랑)마다 날짜 있음(꽉 찬 사각형)·추적(종류 색 배경 흰 ?)·확인 필요(종류 색 배경 흰 !)를 묶어 표시하고, 지난 날짜는 회색 사각형·회색 글자이고, 오늘 날짜는 종류 색 칸 안에 *를 표시합니다. 타임라인 즐겨찾기 별은 노란색 마크입니다.',
                  style: TextStyle(height: 1.45)),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                  '기간은 시작·마감·발표 세 줄로 표시하고, 각 줄 왼쪽 아이콘이 범례 체계입니다. 날짜가 있으면 종류 색으로 꽉 채우고, 추적중이면 종류 색 배경에 흰색 ?, 직접 확인 필요면 흰색 !를 넣으며, 지난 날짜는 회색 사각형이고, 오늘 날짜는 종류 색 칸 안에 *를 표시합니다. 날짜가 하나도 없는 이벤트는 목록·즐겨찾기 목록에서 세 줄 모두 흰색 ?/! 아이콘으로 보입니다.',
                  style: TextStyle(height: 1.45)),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                  '목록·타임라인·즐겨찾기 공통 규칙입니다. 지난 이벤트도 기본으로 표시하며(발표일이 지나도 나중에 볼 수 있게), 각 탭의 "지난 이벤트 숨기기" 토글을 켜면 숨길 수 있습니다. 마감일이 지난 이벤트만 만료로 표시합니다. 마감일이나 발표일이 오늘을 포함해 남아 있으면 만료가 아니며, 오늘 날짜는 회색이 아닌 종류 색 칸 안에 *를 표시합니다. 만료된 이벤트는 회색으로 표시되고, 목록에서는 아래쪽에 취소선과 "만료됨" 배지가 붙습니다. '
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
            '이벤트 정보는 RSS 피드로 수집됩니다. 이미 있는 이벤트가 다시 수집되면 새 항목을 쌓지 않고 기존 항목이 수정되는 업데이트 방식이며, 앱을 열 때마다 최신 피드를 가져와 표시합니다. 아카이브 게시글 전체가 RSS에도 들어가 경품명 미확인 항목도 숨기지 않으므로 RSS 총 피드수와 앱 게시글 수가 같습니다.',
            '앱을 열면 목록이 메인으로 먼저 나옵니다. 하단 탭은 목록·타임라인·즐겨찾기이며, 즐겨찾기 탭은 로그인 전에는 희미하게 표시되며 누르면 로그인 안내가 뜹니다. 목록 탭 상단 검색 영역 아래에 이벤트 목록이 바로 이어지고, 타임라인은 목록 검색과 무관하게 즐겨찾기한 이벤트만 표시됩니다. 왼쪽 위 DropRadar 로고+제목을 누르면 랜딩 페이지(https://devtoxa.github.io/drop_radar/)로 돌아갑니다. 오른쪽 위 전원 버튼으로 종료할 수 있습니다.',
          ]),
          _section('목록 사용법', Icons.search, const [
            '상단에서 검색하고, 바로 아래 표에서 경품명/이벤트명과 기간을 한눈에 봅니다. 검색창 아래에는 관리자 봇 설정에서 켜진 수집 출처가 작은 글씨로 표시됩니다. 검색 전에는 마감 임박 순 전체 목록, 검색하면 같은 화면에서 관련도 순 결과로 바뀝니다. 검색어를 입력한 뒤 엔터를 치거나 검색창 옆 검색 버튼을 누르면 검색됩니다.',
            '타이핑하는 동안에는 목록이 바뀌지 않습니다. 엔터를 치거나 검색 버튼을 누르면 그때 검색 결과로 넘어갑니다. 검색은 먼저 키워드가 경품명·이벤트명 등에 정확히 일치하는 항목을 찾습니다. 정확히 일치하는 결과가 없으면 검색 태그·동의어·글자 유사도로 비슷한 항목을 찾아 "비슷한 검색 결과"라고 표시해 보여줍니다. 단, 카테고리나 즐겨찾기 필터가 걸린 상태에서는 비슷한 결과를 띄우지 않습니다. "폰"으로 검색하면 스마트폰 경품도, "상품권"으로 검색하면 쿠폰·기프트카드도 함께 나옵니다. 카테고리 칩으로 더 좁힐 수 있고, 로그인하면 "즐겨찾기만" 토글도 나타납니다. "검색 지우기"를 누르면 전체 목록으로 돌아갑니다.',
            '검색어와 카테고리 필터는 함께 적용됩니다. 카테고리를 고른 상태에서 검색 결과가 0건이면 추천 상품 목록은 뜨지 않고 0건으로만 표시됩니다. 카테고리가 "전체"일 때 검색 결과가 0건이면 다른 경품을 추천으로 보여줍니다.',
            '아래 페이지 번호로 넘기며 봅니다(페이지당 5개). 표에는 이벤트명·조회·즐겨찾기·상태 컬럼이 있고, 이벤트명 아래 작은 글씨에는 수집 출처와 카테고리가 함께 표시되며, 상태 칸에는 시작·마감·발표 사각형 3칸 레이블([][][])이 표시됩니다. 있는 날짜는 종류 색으로 채우고, 추적중은 흰 ?, 직접 확인 필요는 흰 !, 지난 날짜는 회색, 오늘 날짜는 종류 색 칸 안에 *입니다. 행을 누르면 원본으로 바로 가지 않고 게시글 상세페이지가 열리며, 조회 1회가 기록됩니다. 상세에서 경품명·이벤트명·시작/마감/발표 날짜 세 줄·조회수·즐겨찾기 수와 수집→분석→상태 처리 과정을 보고, "이벤트 페이지로 이동" 버튼이나 원본 링크를 눌러야 확인 후 원본 이벤트 페이지가 열립니다. 상세와 목록·즐겨찾기 행의 참여 체크박스를 체크하면 참여함으로 표시되며, 같은 이벤트 그룹은 함께 체크됩니다. 참여 상태는 로그인 회원별로 DB에 저장됩니다. 상세 하단에서는 이벤트마다 댓글을 볼 수 있고, 로그인한 회원만 댓글을 달 수 있으며 본인 댓글만 삭제할 수 있습니다. 지난 이벤트 댓글도 삭제하지 않고 남습니다. 회원 메뉴의 "내 댓글 관리"에서 본인 댓글을 모아 보고 삭제할 수 있고, 관리자는 모든 댓글을 삭제할 수 있습니다. 관리자 계정은 다른 관리자에게 위임한 뒤 탈퇴할 수 있습니다. 위임은 위임받을 이메일로 인증 메일을 보내고, 그 계정으로 로그인해 인증을 마치고 수락해야 완료되며 인증 전에는 위임 대기 상태입니다.',
          ]),
          _section('타임라인 사용법', Icons.timeline, const [
            '타임라인 탭은 즐겨찾기한 이벤트만 이벤트마다 한 줄 레이어로 표시합니다. 상단에 추적 건수 / 총 건수 형식(예: 추적 3 / 총 5)과 누락 건수(날짜가 없어 타임라인에 그릴 수 없는 건수)를 함께 표시합니다. 총 건수는 즐겨찾기 탭 전체 건수와 같은 기준이며 검색·지난 이벤트 숨김을 해도 바뀌지 않고, 날짜가 하나라도 있어 표현 가능한 이벤트만 행으로 보여줍니다. 목록 탭 검색·카테고리 필터와는 따로 동작합니다. 비로그인이거나 즐겨찾기가 없으면 안내 문구가 표시됩니다.',
            '날짜는 점으로만 표시합니다. 시작은 초록, 마감은 빨강, 발표는 파랑, 지난 날짜는 회색, 오늘 날짜 점에는 *를 표시합니다. 확정 구간은 검은 실선으로 잇고, 가이드선과 화살표는 없습니다.',
            '날짜를 모르는 점은 표시하지 않고 ?/!도 넣지 않습니다. 점선은 아직 추적 중인 미확인 구간만 오늘 이후 부분에 표시하며, 직접 확인 필요와 이미 지난 추적실패 구간은 점선으로 그리지 않습니다.',
            '노란 세로선은 오늘 위치이고, 위 날짜 축에는 표시 범위 시작·오늘·끝이 나옵니다. 오늘 선은 화면 가운데에 고정되고, - / + 버튼으로 볼 수 있는 범위만 단계별로 확대·축소합니다. 기본값은 7일 구간이며 +를 누를수록 14·30·60·90·180·365·730일 단계로 표시 구간이 넓어져 최대 -1년~+1년까지 볼 수 있고, 범위 밖 날짜 점은 표시하지 않으며 연결선은 범위 안에서만 그립니다. 행을 누르면 상세페이지로 이동합니다.',
          ]),
          _dateColorSection(),
          _section('추적중·직접 확인 필요', Icons.help_outline, const [
            '실제 경품명이 확인된 이벤트와 함께, 날짜를 아직 확인 중인 항목도 목록 검색 결과에 함께 나옵니다. 날짜가 없는 칸은 종류 색 배경에 흰색 ?/!를 넣고, 기간 줄에는 추적중 또는 직접 확인 필요로 표시됩니다.',
            '날짜를 아직 찾지 못해 수집·의미분석으로 계속 확인 중인 항목은 "추적중"으로 표시되고, 누락 칸에는 흰색 ?가 들어갑니다.',
            'robots.txt 제한으로 날짜를 확인하지 못했거나, 의미분석 후에도 응모 방법·기간·경품 근거가 부족한 항목은 "직접 확인 필요"로 표시되고, 누락 칸에는 흰색 !가 들어갑니다. 링크를 눌러 직접 확인하세요.',
            '날짜가 하나도 없는 이벤트는 타임라인 행으로 표시하지 않고 상단 누락 건수에만 세며, 목록·즐겨찾기 목록에서는 세 줄 모두 흰색 ?/! 아이콘으로 보입니다. 타임라인에서는 날짜 없는 점과 ?/!를 표시하지 않고, 추적 중인 미확인 구간만 점선으로 표시합니다.',
            '의미분석이 주기적으로 원본을 읽어 빈 날짜·상품명을 채워 나갑니다.',
          ]),
          _section('즐겨찾기와 로그인', Icons.star, const [
            '별 아이콘을 누르면 즐겨찾기에 추가/해제됩니다. 로그인이 필요합니다. 같은 이벤트가 여러 건으로 나뉘어 있어도 하나를 즐겨찾기하면 동일 이벤트 전체가 함께 즐겨찾기되고, 해제할 때도 함께 해제됩니다. 여러 개가 한 번에 처리되면 "동일한 이벤트 N개가 함께 즐겨찾기 처리됐어요" 안내가 뜹니다. 즐겨찾기 목록에는 동일 이벤트가 한 건만 표시됩니다.',
            '로그인은 이메일/비밀번호 직접 입력 또는 Google 로그인을 쓸 수 있습니다.',
            '하단 즐겨찾기 탭은 로그인 전에는 희미하게 표시되고 누르면 로그인 안내가 뜹니다. 로그인하면 선명해지고, 오른쪽 위 회원정보 메뉴의 "즐겨찾기 관리"와 함께 거기서 즐겨찾기 목록을 모아 보고 별을 눌러 해제할 수 있습니다.',
            '이미 지난 즐겨찾기는 목록 아래쪽에 취소선과 회색, "만료됨" 배지로 표시됩니다.',
            '목록의 "즐겨찾기만" 토글은 로그인 상태에서만 보이며, 켜면 즐겨찾기한 이벤트만 보입니다.',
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
// 이벤트 카드 (즐겨찾기 공용)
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
// 2) 목록 뷰: 상단 검색 영역 아래에 이벤트 목록이 바로 이어진다.
//    검색하면 같은 화면에서 목록이 검색 결과로 바뀐다.
//    목록 컬럼: ★ | 경품명/이벤트명 | 기간(■ 시작/마감/발표 3줄), 페이지당 5개
// ─────────────────────────────────────────────────────────────
class SearchView extends StatefulWidget {
  const SearchView({
    super.key,
    required this.events,
    required this.filteredEvents,
    required this.isSimilar,
    required this.recommendations,
    required this.query,
    required this.category,
    required this.favoritesOnly,
    required this.onQueryChanged,
    required this.onCategoryChanged,
    required this.onFavoritesOnlyChanged,
    required this.feedIds,
    required this.favoriteIds,
    required this.isLoggedIn,
    required this.onToggleFavorite,
    required this.onRefresh,
    required this.onLogin,
  });

  final List<PrizeEvent> events; // 피드 + 만료 즐겨찾기 병합본
  final List<PrizeEvent> filteredEvents; // 목록 탭 검색 결과
  final bool isSimilar;
  final List<PrizeEvent> recommendations;
  final String query;
  final String? category;
  final bool favoritesOnly;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<String?> onCategoryChanged;
  final ValueChanged<bool> onFavoritesOnlyChanged;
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
  static const _pageSize = 5;
  bool _hidePast = false; // 기본값: 지난 이벤트도 표시

  // 이벤트별 조회수·즐겨찾기 수 (event_id 기준). RPC 집계 결과만 받으며
  // 누가 조회/즐겨찾기했는지는 노출하지 않는다. 못 불러오면 0으로 표시한다.
  Map<String, int>? _viewCounts;
  Map<String, int>? _favoriteCounts;

  // 검색창 아래 수집 출처: 관리자 봇 설정에서 켜진 소스만 표시한다.
  // 설정을 못 읽으면 기본 켜진 소스로 표시한다.
  static const _sourceLabels = {
    'bing_news': '빙 뉴스',
    'danawa': '다나와',
    'compuzone': '컴퓨존',
    'ppomppu': '뽐뿌 이벤트게시판',
  };
  List<String> _enabledSourceLabels = _sourceLabels.values.toList();

  @override
  void initState() {
    super.initState();
    _loadCounts();
    _loadSources();
  }

  Future<void> _loadSources() async {
    if (!supabaseConfigured || debugDisableSupabaseLoads) return;
    try {
      await ensureSupabase();
      final rows = await supabase.from('bot_settings').select('key,value');
      final values = <String, bool>{
        for (final r in rows)
          if (r['key'] is String) r['key'] as String: r['value'] == true,
      };
      if (!mounted) return;
      setState(() {
        _enabledSourceLabels = [
          for (final e in _sourceLabels.entries)
            if (values['source_${e.key}_enabled'] == true) e.value,
        ];
      });
    } catch (_) {
      // 설정을 못 읽으면 기본 켜진 소스 목록을 그대로 표시한다.
    }
  }

  @override
  void didUpdateWidget(SearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query ||
        oldWidget.category != widget.category ||
        oldWidget.favoritesOnly != widget.favoritesOnly) {
      _page = 0;
    }
    // 즐겨찾기를 바꾸면 즐겨찾기 수도 다시 집계한다.
    if (oldWidget.favoriteIds.length != widget.favoriteIds.length ||
        !oldWidget.favoriteIds.containsAll(widget.favoriteIds)) {
      _loadCounts();
    }
  }

  Future<void> _loadCounts() async {
    try {
      final counts = await loadPopularityCounts();
      if (!mounted || counts == null) return;
      setState(() {
        _viewCounts = counts.views;
        _favoriteCounts = counts.favorites;
      });
    } catch (_) {
      // SQL 적용 전이거나 네트워크 오류면 카운트는 0으로 표시한다.
    }
  }

  int _groupCount(Map<String, int>? counts, PrizeEvent e) {
    if (counts == null) return 0;
    var total = 0;
    for (final id in favoriteGroupIds(e, widget.events)) {
      total += counts[id] ?? 0;
    }
    return total;
  }

  /// 별 클릭 즉시 즐겨찾기 수를 ±1 반영한다(새로고침·집계 재조회 대기 없음).
  /// 동일 이벤트 그룹은 그룹 guid마다 DB 연결이 생기므로 guid별로 조정해
  /// 그룹 합산 표시와 맞춘다. 이후 didUpdateWidget의 집계 재조회로
  /// 실제 DB 값과 다시 맞춘다.
  void _handleToggleFavorite(PrizeEvent e) {
    if (widget.isLoggedIn) {
      final groupIds = favoriteGroupIds(e, widget.events);
      final isFav = groupIds.any(widget.favoriteIds.contains);
      final delta = isFav ? -1 : 1;
      setState(() {
        final counts = {...?_favoriteCounts};
        for (final id in groupIds) {
          final next = (counts[id] ?? 0) + delta;
          counts[id] = next < 0 ? 0 : next;
        }
        _favoriteCounts = counts;
      });
    }
    widget.onToggleFavorite(e);
  }

  final _searchCtrl = TextEditingController();
  // 검색어가 생기면 헤더의 로고 영역이 접혀 위젯 트리 위치가 바뀌는데,
  // 키가 없으면 검색창이 재생성돼 포커스가 풀리고 다음 글자를 못 친다.
  // GlobalKey로 State와 FocusNode를 그대로 유지한다.
  final _searchFieldKey = GlobalKey();
  final _scrollCtrl = ScrollController();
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
    setState(() => _page = 0);
    widget.onQueryChanged(q);
  }

  /// 상단 검색 영역: 오른쪽 위에 작게 배치하고 스크롤과 분리해 고정한다.
  Widget _searchHeader(String q, int total,
      {bool hasRecommendations = false, bool isSimilar = false}) {
    final compact = isCompactWidth(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 9999 : 430),
              child: Row(
                children: [
                  Expanded(
                    child: SearchField(
                      key: _searchFieldKey,
                      controller: _searchCtrl,
                      hintText: '상품명·이벤트·카테고리 검색',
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
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    child: const Text('검색',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _enabledSourceLabels.isEmpty
                ? '수집 출처: 없음'
                : '수집 출처: ${_enabledSourceLabels.join(' · ')}',
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
          ),
          if (q.isNotEmpty) ...[
            const SizedBox(height: 6),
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
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.query.trim();
    final filtered = _hidePast
        ? widget.filteredEvents.where((e) => !isPastEvent(e)).toList()
        : widget.filteredEvents;
    final isSimilar = widget.isSimilar;
    final recommendations = _hidePast
        ? widget.recommendations.where((e) => !isPastEvent(e)).toList()
        : widget.recommendations;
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
            // 검색창·수집 출처·카테고리 필터·표 헤더는 위에 고정하고
            // 목록 표만 스크롤한다.
            _searchHeader(q, total,
                hasRecommendations: recommendations.isNotEmpty,
                isSimilar: isSimilar),
            const SizedBox(height: 6),
            EventFilterBar(
              // 아카이브 전체 표시라 카테고리도 전체 이벤트 기준으로 센다.
              categories: categoriesOf(widget.events),
              category: widget.category,
              favoritesOnly: widget.favoritesOnly,
              showFavorites: widget.isLoggedIn,
              onCategory: (c) {
                setState(() => _page = 0);
                widget.onCategoryChanged(c);
              },
              onFavoritesOnly: (v) {
                if (v && !widget.isLoggedIn) {
                  widget.onLogin();
                  return;
                }
                setState(() => _page = 0);
                widget.onFavoritesOnlyChanged(v);
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Align(
                alignment: Alignment.centerRight,
                child: HidePastToggle(
                  value: _hidePast,
                  onChanged: (v) => setState(() {
                    _hidePast = v;
                    _page = 0;
                  }),
                ),
              ),
            ),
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
                                widget.favoritesOnly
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

  // Expanded를 여기서 반환하면 SizedBox(width:...) 안에 넣는 고정 너비
  // 셀(조회·즐겨찾기·상태)에서 ParentData 오류가 나 화면이 회색으로 덮인다.
  // 셀 자체만 반환하고, 늘어나는 이벤트명 셀은 호출 쪽에서 Expanded로 감싼다.
  Widget _headerCell(String text, {bool center = false}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: const BoxDecoration(
        color: headerGreen,
        border: Border(right: BorderSide(color: Color(0xFFBFE6CF))),
      ),
      child: Text(
        text,
        textAlign: center ? TextAlign.center : TextAlign.left,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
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
          Expanded(flex: 6, child: _headerCell('이벤트명')),
          SizedBox(
              width: compact ? 42 : 54, child: _headerCell('조회', center: true)),
          SizedBox(
              width: compact ? 48 : 72,
              child: _headerCell(compact ? '즐겨' : '즐겨찾기', center: true)),
          SizedBox(
              width: compact ? 44 : 60,
              child: _headerCell(compact ? '참여수' : '참여 수', center: true)),
          SizedBox(
              width: compact ? 88 : 96, child: _headerCell('상태', center: true)),
          SizedBox(
            width: compact ? 44 : 52,
            child: _headerCell('참여', center: true),
          ),
        ],
      ),
    );
  }

  Widget _listRow(PrizeEvent e) {
    final isFav = widget.favoriteIds.contains(e.id);
    final name = e.displayName;
    // 이벤트명 아래 작은 글씨에는 수집 출처와 카테고리를 둘 다 보여준다.
    final sub = '${sourceLabelOf(e)} · ${e.category}';
    final expired = isExpiredEvent(e, widget.feedIds);
    // 지난 날짜가 하나라도 있으면 행 전체를 회색으로.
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
          onTap: () {
            Navigator.of(context)
                .push(
                  MaterialPageRoute(
                    builder: (_) => EventDetailPage(
                      event: e,
                      allEvents: widget.events,
                      isFavorite: isFav,
                      onToggleFavorite: _handleToggleFavorite,
                      initialViewCount: _groupCount(_viewCounts, e),
                      initialFavoriteCount: _groupCount(_favoriteCounts, e),
                      initialParticipationCount:
                          participationGroupCount(e, widget.events),
                    ),
                  ),
                )
                .then((_) => _loadCounts());
          },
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
                      onPressed: () => _handleToggleFavorite(e),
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
                              child: ValueListenableBuilder<int>(
                                valueListenable: visitedVersion,
                                builder: (context, _, __) => Text(
                                  name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: isCompactWidth(context) ? 14 : 15,
                                    height: 1.3,
                                    fontWeight: FontWeight.w600,
                                    color: pastRow
                                        ? Colors.grey.shade500
                                        : visitedTitleColor(e),
                                    decoration: pastRow
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                            ValueListenableBuilder<int>(
                              valueListenable: commentCountVersion,
                              builder: (context, _, __) {
                                final count =
                                    commentGroupCount(e, widget.events);
                                if (count <= 0) {
                                  return const SizedBox.shrink();
                                }
                                return Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: CommentCountBadge(count: count),
                                );
                              },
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
                SizedBox(
                  width: isCompactWidth(context) ? 42 : 54,
                  child: Container(
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      border:
                          Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                    ),
                    child: Text('${_groupCount(_viewCounts, e)}',
                        style: TextStyle(
                            fontSize: 13, color: Colors.grey.shade700)),
                  ),
                ),
                SizedBox(
                  width: isCompactWidth(context) ? 48 : 72,
                  child: Container(
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      border:
                          Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                    ),
                    child: Text('${_groupCount(_favoriteCounts, e)}',
                        style: TextStyle(
                            fontSize: 13, color: Colors.grey.shade700)),
                  ),
                ),
                SizedBox(
                  width: isCompactWidth(context) ? 44 : 60,
                  child: Container(
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      border:
                          Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                    ),
                    child: ValueListenableBuilder<int>(
                      valueListenable: participationCountVersion,
                      builder: (context, _, __) => Text(
                        '${participationGroupCount(e, widget.events)}',
                        style: TextStyle(
                            fontSize: 13, color: Colors.grey.shade700),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: isCompactWidth(context) ? 88 : 96,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 10,
                    ),
                    child: Align(
                      alignment: Alignment.center,
                      child: PeriodSquares(event: e, dimmed: expired),
                    ),
                  ),
                ),
                SizedBox(
                  width: isCompactWidth(context) ? 44 : 52,
                  child: Container(
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      border:
                          Border(left: BorderSide(color: Color(0xFFE3E3E6))),
                    ),
                    child: ParticipationCheckbox(
                      event: e,
                      pool: widget.events,
                    ),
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
class FavoritesView extends StatefulWidget {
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

  @override
  State<FavoritesView> createState() => _FavoritesViewState();
}

class _FavoritesViewState extends State<FavoritesView> {
  static const _pageSize = 5;
  bool _hidePast = false; // 기본값: 지난 이벤트도 표시
  int _page = 0;
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _setQuery(String q) {
    setState(() {
      _query = q;
      _page = 0;
    });
  }

  @override
  void initState() {
    super.initState();
    loadPopularityCounts().then((_) {
      if (mounted) setState(() {});
    }).catchError((_) {});
  }

  bool _isPast(PrizeEvent e, DateTime today) =>
      isExpiredEvent(e, widget.feedIds, today);

  @override
  Widget build(BuildContext context) {
    if (!widget.isLoggedIn) {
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
                onPressed: widget.onLogin,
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
      widget.events.where((e) => widget.favoriteIds.contains(e.id)).toList(),
      widget.events,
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
    final searched = searchWithin(favorites, _query);
    final visible = _hidePast
        ? searched.results.where((e) => !isPastEvent(e, today)).toList()
        : searched.results;
    // 페이지당 5개씩 나눠 보여준다. 섹션 구분은 페이지 안에서 유지한다.
    final totalPages =
        visible.isEmpty ? 1 : ((visible.length - 1) ~/ _pageSize) + 1;
    final page = _page.clamp(0, totalPages - 1);
    final pageItems = visible.skip(page * _pageSize).take(_pageSize).toList();
    // 확인 필요·추적중은 별도 섹션으로 구분해 보여준다.
    final attention = pageItems.where((e) => e.needsAttention).toList();
    final normal = pageItems.where((e) => !e.needsAttention).toList();
    final hasAttention = visible.any((e) => e.needsAttention);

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
                  HidePastToggle(
                    value: _hidePast,
                    onChanged: (v) => setState(() {
                      _hidePast = v;
                      _page = 0;
                    }),
                  ),
                  if (isCompactWidth(context)) const DateLegend(compact: true),
                ],
              ),
            ),
            TabSearchBar(
              controller: _searchCtrl,
              query: _query,
              resultCount: visible.length,
              isSimilar: searched.isSimilar,
              onSubmitted: _setQuery,
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isCompactWidth(context) ? 10 : 16,
              ),
              child: _header(context),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: widget.onRefresh,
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
                    : ListView(
                        padding: EdgeInsets.fromLTRB(
                          isCompactWidth(context) ? 10 : 16,
                          0,
                          isCompactWidth(context) ? 10 : 16,
                          16,
                        ),
                        children: [
                          if (visible.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(32),
                              child: Center(
                                child: Text(
                                  '검색 결과가 없습니다.',
                                  style: TextStyle(color: Colors.grey.shade600),
                                ),
                              ),
                            ),
                          if (attention.isNotEmpty) ...[
                            _sectionHeader(
                              context,
                              '확인 필요·추적중',
                              visible.where((e) => e.needsAttention).length,
                              attention: true,
                            ),
                            for (final e in attention) _row(context, e, today),
                          ],
                          if (hasAttention && normal.isNotEmpty)
                            _sectionHeader(
                              context,
                              '정상',
                              visible.where((e) => !e.needsAttention).length,
                              attention: false,
                            ),
                          for (final e in normal) _row(context, e, today),
                        ],
                      ),
              ),
            ),
            if (visible.length > _pageSize)
              PagingBar(
                page: page,
                totalPages: totalPages,
                onPageChanged: (p) => setState(() => _page = p),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(
    BuildContext context,
    String title,
    int count, {
    required bool attention,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      decoration: BoxDecoration(
        color: attention ? Colors.amber.shade50 : Colors.grey.shade50,
        border: const Border(
          left: BorderSide(color: Color(0xFFE3E3E6)),
          right: BorderSide(color: Color(0xFFE3E3E6)),
          bottom: BorderSide(color: Color(0xFFE3E3E6)),
        ),
      ),
      child: Row(
        children: [
          if (attention) ...[
            Icon(Icons.help_outline, size: 17, color: Colors.amber.shade800),
            const SizedBox(width: 6),
          ],
          Text(
            title,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
          ),
          const SizedBox(width: 6),
          Text(
            '$count건',
            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
          ),
        ],
      ),
    );
  }

  // Expanded를 여기서 반환하면 SizedBox(width:...) 안에 넣는 고정 너비
  // 셀(조회·즐겨찾기·상태)에서 ParentData 오류가 나 화면이 회색으로 덮인다.
  // 셀 자체만 반환하고, 늘어나는 이벤트명 셀은 호출 쪽에서 Expanded로 감싼다.
  Widget _headerCell(String text, {bool center = false}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: const BoxDecoration(
        color: headerGreen,
        border: Border(right: BorderSide(color: Color(0xFFBFE6CF))),
      ),
      child: Text(
        text,
        textAlign: center ? TextAlign.center : TextAlign.left,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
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
          Expanded(flex: 6, child: _headerCell('이벤트명')),
          SizedBox(
              width: compact ? 44 : 60,
              child: _headerCell(compact ? '참여수' : '참여 수', center: true)),
          SizedBox(
              width: compact ? 88 : 96, child: _headerCell('상태', center: true)),
          SizedBox(
            width: compact ? 44 : 52,
            child: _headerCell('참여', center: true),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, PrizeEvent e, DateTime today) {
    final past = _isPast(e, today);
    final name = e.displayName;
    final sub = e.category;
    final nameStyle = TextStyle(
      fontSize: isCompactWidth(context) ? 14 : 15,
      height: 1.3,
      fontWeight: FontWeight.w600,
      color: past ? Colors.grey.shade500 : visitedTitleColor(e),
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
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => EventDetailPage(
              event: e,
              allEvents: widget.events,
              isFavorite: true,
              onToggleFavorite: widget.onToggleFavorite,
              initialParticipationCount:
                  participationGroupCount(e, widget.events),
            ),
          ),
        ),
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
                    border: Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: ValueListenableBuilder<int>(
                              valueListenable: visitedVersion,
                              builder: (context, _, __) => Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: nameStyle.copyWith(
                                  color: past
                                      ? Colors.grey.shade500
                                      : visitedTitleColor(e),
                                ),
                              ),
                            ),
                          ),
                          ValueListenableBuilder<int>(
                            valueListenable: commentCountVersion,
                            builder: (context, _, __) {
                              final count = commentGroupCount(e, widget.events);
                              if (count <= 0) {
                                return const SizedBox.shrink();
                              }
                              return Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: CommentCountBadge(count: count),
                              );
                            },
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
              SizedBox(
                width: isCompactWidth(context) ? 44 : 60,
                child: Container(
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    border: Border(right: BorderSide(color: Color(0xFFE3E3E6))),
                  ),
                  child: ValueListenableBuilder<int>(
                    valueListenable: participationCountVersion,
                    builder: (context, _, __) => Text(
                      '${participationGroupCount(e, widget.events)}',
                      style:
                          TextStyle(fontSize: 13, color: Colors.grey.shade700),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: isCompactWidth(context) ? 88 : 96,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 10,
                  ),
                  child: Align(
                    alignment: Alignment.center,
                    child: PeriodSquares(event: e, dimmed: past),
                  ),
                ),
              ),
              SizedBox(
                width: isCompactWidth(context) ? 44 : 52,
                child: Container(
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    border: Border(left: BorderSide(color: Color(0xFFE3E3E6))),
                  ),
                  child: ParticipationCheckbox(event: e, pool: widget.events),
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
// 3) 타임라인 뷰: 즐겨찾기한 이벤트만 한 줄 레이어로 표시한다.
//    점만 찍고(시작 초록·마감 빨강·발표 파랑·지난 날짜 회색),
//    확정 구간은 검은 실선, 날짜를 모르는 영역은 그 방향으로
//    검은 점선으로 강조한다. 가이드선·화살표·?/! 표시는 없다.
// ─────────────────────────────────────────────────────────────

/// 타임라인 전체 표시 범위. 오늘 선을 가운데에 고정하기 위해
/// 오늘을 기준으로 양쪽 같은 일수만큼 넓힌다.
({DateTime start, DateTime end}) timelineRange(
  List<PrizeEvent> events,
  DateTime today,
) {
  final t = DateTime(today.year, today.month, today.day);
  var maxDistanceDays = 7;
  for (final e in events) {
    for (final d in [e.startDate, e.endDate, e.announceDate]) {
      if (d == null) continue;
      final day = DateTime(d.year, d.month, d.day);
      maxDistanceDays =
          math.max(maxDistanceDays, day.difference(t).inDays.abs());
    }
  }
  final span = Duration(days: maxDistanceDays + 2);
  return (start: t.subtract(span), end: t.add(span));
}

/// +/- 단계 값(일수)으로 잡은 표시 구간.
/// 오늘 선은 화면 가운데에 고정되고, +/- 버튼으로
/// 볼 수 있는 범위만 확대·축소한다. 기본값 7일.
({DateTime start, DateTime end}) timelineSpanRange(
    int spanDays, DateTime today) {
  final t = DateTime(today.year, today.month, today.day);
  final days = spanDays.abs() < 1 ? 1 : spanDays.abs();
  final half = Duration(hours: days * 12);
  return (start: t.subtract(half), end: t.add(half));
}

enum TimelineSegmentKind { solid, dashed }

/// 타임라인 연결선 한 구간. 확정 구간은 solid, 날짜를 모르는
/// 영역은 dashed로 그 방향까지 이어진다.
class TimelineSegment {
  const TimelineSegment({
    required this.from,
    required this.to,
    required this.kind,
  });

  final DateTime from;
  final DateTime to;
  final TimelineSegmentKind kind;
}

/// 이벤트 하나의 연결선 구간들.
/// - 시작·마감·발표가 모두 있으면 확정 구간을 실선으로 잇는다.
/// - 점선은 아직 추적 중인(status=tracking) 미확인 구간만, 오늘 이후
///   부분만 표시한다. 직접 확인 필요와 이미 지난 추적실패 구간은
///   점선으로 그리지 않는다.
List<TimelineSegment> timelineSegments(
  PrizeEvent event,
  DateTime rangeStart,
  DateTime rangeEnd, {
  DateTime? today,
}) {
  final now = DateTime.now();
  final t = today ?? DateTime(now.year, now.month, now.day);
  // 점선은 아직 추적 중인 미확인 구간만 표시한다.
  // 직접 확인 필요(robots 차단·근거 부족)와 이미 지난 시점의
  // 추적실패 구간은 점선으로 그리지 않는다.
  final dashedAllowed = event.status == 'tracking' && !isEventEnded(event, t);
  TimelineSegment? dashed(DateTime from, DateTime to) {
    if (!dashedAllowed) return null;
    final clippedFrom = from.isBefore(t) ? t : from;
    if (!clippedFrom.isBefore(to)) return null;
    return TimelineSegment(
      from: clippedFrom,
      to: to,
      kind: TimelineSegmentKind.dashed,
    );
  }

  final dates = [event.startDate, event.endDate, event.announceDate];
  final known = <(int, DateTime)>[
    for (var i = 0; i < dates.length; i++)
      if (dates[i] != null)
        (i, DateTime(dates[i]!.year, dates[i]!.month, dates[i]!.day)),
  ];
  if (known.isEmpty) {
    final segment = dashed(rangeStart, rangeEnd);
    return [if (segment != null) segment];
  }
  final segments = <TimelineSegment>[];
  if (known.first.$1 > 0) {
    final segment = dashed(rangeStart, known.first.$2);
    if (segment != null) segments.add(segment);
  }
  for (var i = 0; i + 1 < known.length; i++) {
    final adjacent = known[i + 1].$1 - known[i].$1 == 1;
    if (adjacent) {
      segments.add(
        TimelineSegment(
          from: known[i].$2,
          to: known[i + 1].$2,
          kind: TimelineSegmentKind.solid,
        ),
      );
    } else {
      final segment = dashed(known[i].$2, known[i + 1].$2);
      if (segment != null) segments.add(segment);
    }
  }
  if (known.last.$1 < dates.length - 1) {
    final segment = dashed(known.last.$2, rangeEnd);
    if (segment != null) segments.add(segment);
  }
  return segments;
}

class TimelineView extends StatefulWidget {
  const TimelineView({
    super.key,
    required this.events,
    required this.favoriteIds,
    required this.isLoggedIn,
    required this.onToggleFavorite,
    required this.onLogin,
  });

  final List<PrizeEvent> events; // 전체 이벤트 (타임라인 안에서 즐겨찾기만 표시)
  final Set<String> favoriteIds;
  final bool isLoggedIn;
  final void Function(PrizeEvent) onToggleFavorite;
  final VoidCallback onLogin;

  @override
  State<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends State<TimelineView> {
  static const _spanSteps = [7, 14, 30, 60, 90, 180, 365, 730]; // 최대 730일 = -1년~+1년
  static const _pageSize = 5;
  bool _hidePast = false; // 기본값: 지난 이벤트도 표시
  int _spanIndex = 0; // 기본 7일, +/-로 단계별 확대·축소
  int _page = 0;
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _setQuery(String q) {
    setState(() {
      _query = q;
      _page = 0;
    });
  }

  int get _spanDays => _spanSteps[_spanIndex];

  List<PrizeEvent> _favorites(DateTime today) {
    final favorites = dedupeSameEvents(
      widget.events.where((e) => widget.favoriteIds.contains(e.id)).toList(),
      widget.events,
    );
    DateTime? nextMilestone(PrizeEvent e) {
      final upcoming = [e.startDate, e.endDate, e.announceDate]
          .whereType<DateTime>()
          .map((d) => DateTime(d.year, d.month, d.day))
          .where((d) => !d.isBefore(today))
          .toList()
        ..sort();
      return upcoming.isEmpty ? null : upcoming.first;
    }

    favorites.sort((a, b) {
      final an = nextMilestone(a);
      final bn = nextMilestone(b);
      if (an != null && bn != null) {
        final byNext = an.compareTo(bn);
        if (byNext != 0) return byNext;
      } else if (an != null) {
        return -1; // 다가오는 일정이 있는 이벤트를 위로
      } else if (bn != null) {
        return 1;
      }
      final byEnd = compareByEnd(a, b);
      if (byEnd != 0) return byEnd;
      return a.displayName.compareTo(b.displayName);
    });
    return favorites;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isLoggedIn) {
      return _empty(
        context,
        title: '타임라인은 로그인이 필요합니다.',
        message: '로그인하면 즐겨찾기한 이벤트의\n시작·마감·발표 흐름을 볼 수 있습니다.',
        showLogin: true,
      );
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final favorites = _favorites(today);
    if (favorites.isEmpty) {
      return _empty(
        context,
        title: '즐겨찾기한 이벤트가 없습니다.',
        message: '목록에서 별을 눌러 즐겨찾기하면\n타임라인에 표시됩니다.',
        showLogin: false,
      );
    }

    final searchedAll = searchWithin(favorites, _query);
    final searched = _hidePast
        ? (
            results: searchedAll.results
                .where((e) => !isPastEvent(e, today))
                .toList(),
            isSimilar: searchedAll.isSimilar,
          )
        : searchedAll;
    // 날짜가 하나라도 있어 표현 가능한 이벤트만 타임라인 행으로 보여준다.
    // 날짜가 전혀 없는 건은 누락으로 세어 상단에 건수만 표시한다.
    final visible = searched.results.where((e) => e.hasAnyDate).toList();
    // 총 건수는 검색·지난 이벤트 숨김과 무관하게 즐겨찾기 전체 건수다.
    // 즐겨찾기 탭의 전체 건수와 같은 기준(동일 이벤트 그룹 대표 1건)이다.
    final totalCount = favorites.length;
    final missingCount = favorites.where((e) => !e.hasAnyDate).length;
    final searchedMissingCount = searched.results.length - visible.length;
    final totalPages =
        visible.isEmpty ? 1 : ((visible.length - 1) ~/ _pageSize) + 1;
    final page = _page.clamp(0, totalPages - 1);
    final pageItems = visible.skip(page * _pageSize).take(_pageSize).toList();
    final range = timelineSpanRange(_spanDays, today);
    final compact = isCompactWidth(context);
    final nameWidth = compact ? 132.0 : 420.0;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 첫 줄: 제목 + 추적/총·누락 건수
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      const Icon(Icons.timeline, size: 22),
                      const Text(
                        '타임라인',
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        '추적 ${visible.length} / 총 $totalCount '
                        '· 누락 $missingCount건(날짜 없음)',
                        style:
                            TextStyle(fontSize: 13, color: Colors.grey.shade600),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // 둘째 줄: 범례 + 점선 설명
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      _legendDot(startColor, '시작'),
                      _legendDot(endColor, '마감'),
                      _legendDot(announceColor, '발표'),
                      _legendDot(expiredColor, '지난 날짜'),
                      Text(
                        '점선은 추적중 구간',
                        style:
                            TextStyle(fontSize: 12, color: Colors.grey.shade600),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  // 셋째 줄: 지난 이벤트 숨기기 토글 (검색창과 분리)
                  Align(
                    alignment: Alignment.centerRight,
                    child: HidePastToggle(
                      value: _hidePast,
                      onChanged: (v) => setState(() {
                        _hidePast = v;
                        _page = 0;
                      }),
                    ),
                  ),
                ],
              ),
            ),
            TabSearchBar(
              controller: _searchCtrl,
              query: _query,
              resultCount: visible.length,
              isSimilar: searched.isSimilar,
              onSubmitted: _setQuery,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove),
                    tooltip: '범위 축소',
                    onPressed: _spanIndex <= 0
                        ? null
                        : () => setState(() => _spanIndex--),
                  ),
                  SizedBox(
                    width: 72,
                    child: Text(
                      '$_spanDays일',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add),
                    tooltip: '범위 확대',
                    onPressed: _spanIndex >= _spanSteps.length - 1
                        ? null
                        : () => setState(() => _spanIndex++),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(compact ? 10 : 16, 0, 16, 4),
              child: Row(
                children: [
                  SizedBox(
                    width: nameWidth,
                    child: Text(
                      '이벤트',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _TimelineAxis(
                      rangeStart: range.start,
                      rangeEnd: range.end,
                      today: today,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Text(
                        searched.results.isEmpty
                            ? '검색 결과가 없습니다.'
                            : '날짜가 없어 타임라인에 표시할 수 있는 '
                                '이벤트가 없습니다. '
                                '누락 $searchedMissingCount건은 목록·즐겨찾기에서 '
                                '확인할 수 있습니다.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey.shade600),
                      ),
                    )
                  : ListView.builder(
                      padding: EdgeInsets.fromLTRB(
                        compact ? 10 : 16,
                        0,
                        16,
                        16,
                      ),
                      itemCount: pageItems.length,
                      itemBuilder: (context, i) => _row(
                        context,
                        pageItems[i],
                        today: today,
                        rangeStart: range.start,
                        rangeEnd: range.end,
                        nameWidth: nameWidth,
                        alternate: i.isOdd,
                      ),
                    ),
            ),
            if (visible.length > _pageSize)
              PagingBar(
                page: page,
                totalPages: totalPages,
                onPageChanged: (p) => setState(() => _page = p),
              ),
          ],
        ),
      ),
    );
  }

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }

  Widget _empty(
    BuildContext context, {
    required String title,
    required String message,
    required bool showLogin,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.timeline, size: 56, color: Colors.grey.shade400),
            const SizedBox(height: 16),
            Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade600, height: 1.4),
            ),
            if (showLogin) ...[
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: widget.onLogin,
                icon: const Icon(Icons.login, size: 18),
                label: const Text('로그인'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    PrizeEvent event, {
    required DateTime today,
    required DateTime rangeStart,
    required DateTime rangeEnd,
    required double nameWidth,
    required bool alternate,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: alternate ? Colors.grey.shade50 : Colors.white,
        border: const Border(
          bottom: BorderSide(color: Color(0xFFE3E3E6)),
        ),
      ),
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => EventDetailPage(
              event: event,
              allEvents: widget.events,
              isFavorite: true,
              onToggleFavorite: widget.onToggleFavorite,
            ),
          ),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 46),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: nameWidth,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        event.displayName,
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.25,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: CustomPaint(
                    painter: _TimelineRowPainter(
                      event: event,
                      today: today,
                      rangeStart: rangeStart,
                      rangeEnd: rangeEnd,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 날짜 축: 범위 시작·오늘·범위 끝을 표시한다.
/// 시작/끝은 윗줄, 오늘은 아랫줄에 둬 라벨이 겹치지 않게 한다.
class _TimelineAxis extends StatelessWidget {
  const _TimelineAxis({
    required this.rangeStart,
    required this.rangeEnd,
    required this.today,
  });

  final DateTime rangeStart;
  final DateTime rangeEnd;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 11.5, color: Colors.grey.shade600);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final todayX = _timelineX(today, rangeStart, rangeEnd, width);
        const todayLabelWidth = 76.0;
        final todayLeft = (todayX - todayLabelWidth / 2)
            .clamp(0.0, math.max(0.0, width - todayLabelWidth))
            .toDouble();
        return SizedBox(
          height: 38,
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                child: Text(fmtDate(rangeStart), style: style),
              ),
              Positioned(
                right: 0,
                top: 0,
                child: Text(fmtDate(rangeEnd), style: style),
              ),
              Positioned(
                left: todayLeft,
                top: 18,
                width: todayLabelWidth,
                child: Text(
                  '오늘 ${fmtDate(today)}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFB45309),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

double _timelineX(
  DateTime date,
  DateTime rangeStart,
  DateTime rangeEnd,
  double width,
) {
  const inset = 8.0;
  final total = rangeEnd.difference(rangeStart).inMinutes;
  if (total <= 0 || width <= inset * 2) return width / 2;
  final day = DateTime(date.year, date.month, date.day);
  final fraction =
      (day.difference(rangeStart).inMinutes / total).clamp(0.0, 1.0);
  return inset + fraction * (width - inset * 2);
}

class _TimelineRowPainter extends CustomPainter {
  const _TimelineRowPainter({
    required this.event,
    required this.today,
    required this.rangeStart,
    required this.rangeEnd,
  });

  final PrizeEvent event;
  final DateTime today;
  final DateTime rangeStart;
  final DateTime rangeEnd;

  @override
  void paint(Canvas canvas, Size size) {
    final centerY = size.height / 2;

    // 오늘 위치 노란 세로선 (레이어 전체를 관통)
    final todayX = _timelineX(today, rangeStart, rangeEnd, size.width);
    canvas.drawLine(
      Offset(todayX, 2),
      Offset(todayX, size.height - 2),
      Paint()
        ..color = favoriteStarColor
        ..strokeWidth = 2,
    );

    // 연결선: 확정 구간 검은 실선, 모르는 영역 검은 점선
    final linePaint = Paint()
      ..color = Colors.black
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final segment
        in timelineSegments(event, rangeStart, rangeEnd, today: today)) {
      // 범위 밖 구간은 그리지 않고, 걸친 구간은 범위 안에서만 그린다.
      if (segment.to.isBefore(rangeStart) || segment.from.isAfter(rangeEnd)) {
        continue;
      }
      final x1 = _timelineX(segment.from, rangeStart, rangeEnd, size.width);
      final x2 = _timelineX(segment.to, rangeStart, rangeEnd, size.width);
      final left = math.min(x1, x2);
      final right = math.max(x1, x2);
      if (segment.kind == TimelineSegmentKind.solid) {
        canvas.drawLine(
            Offset(left, centerY), Offset(right, centerY), linePaint);
      } else {
        const dash = 6.0;
        const gap = 5.0;
        var x = left;
        while (x < right) {
          canvas.drawLine(
            Offset(x, centerY),
            Offset(math.min(x + dash, right), centerY),
            linePaint,
          );
          x += dash + gap;
        }
      }
    }

    // 날짜 점: 있는 날짜만 찍고, 지난 날짜는 회색이다.
    final points = <(DateTime?, Color)>[
      (event.startDate, startColor),
      (event.endDate, endColor),
      (event.announceDate, announceColor),
    ];
    for (final (date, color) in points) {
      if (date == null) continue;
      // 범위 밖 날짜 점은 표시하지 않는다.
      final day = DateTime(date.year, date.month, date.day);
      if (day.isBefore(rangeStart) || day.isAfter(rangeEnd)) continue;
      final center = Offset(
        _timelineX(date, rangeStart, rangeEnd, size.width),
        centerY,
      );
      canvas.drawCircle(
        center,
        6,
        Paint()..color = dateDotColor(date, color, today),
      );
      canvas.drawCircle(
        center,
        6,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      if (isTodayDate(date, today)) {
        final star = TextPainter(
          text: const TextSpan(
            text: '*',
            style: TextStyle(
              color: Colors.white,
              fontSize: 11,
              height: 1,
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        star.paint(
          canvas,
          center - Offset(star.width / 2, star.height / 2),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TimelineRowPainter oldDelegate) =>
      oldDelegate.event != event ||
      oldDelegate.today != today ||
      oldDelegate.rangeStart != rangeStart ||
      oldDelegate.rangeEnd != rangeEnd;
}
