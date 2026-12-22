import 'dart:convert';

import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  test('아카이브 전체를 파싱한다: 지난 이벤트와 경품명 미확인 포함', () {
    final events = parseArchiveEvents(
      jsonEncode({
        'count': 3,
        'items': [
          {
            'guid': 'danawa:old',
            'title': '지난 이벤트',
            'event_name': '지난 이벤트',
            'url': 'https://example.com/old',
            'category': 'pc-it',
            'prize_name': '상품권',
            'start_date': '2026-11-01',
            'end_date': '2026-11-10',
            'announce_date': '2026-11-12',
            'first_seen': '2026-11-01',
            'merged_guids': <String>[],
            'search_tags': ['상품권'],
            'tags': <String>[],
            'robots_blocked': false,
          },
          {
            'guid': 'bing:no-prize',
            'title': '경품명 미확인 이벤트',
            'event_name': '경품명 미확인 이벤트',
            'url': 'https://example.com/no-prize',
            'category': 'etc',
            'prize_name': '',
            'start_date': null,
            'end_date': null,
            'announce_date': null,
            'first_seen': '2026-12-20',
            'merged_guids': <String>[],
            'search_tags': <String>[],
            'tags': <String>[],
            'robots_blocked': true,
          },
          {
            'guid': 'bing:recent-no-date',
            'title': '최근 발견 날짜 미확인',
            'event_name': '최근 발견 날짜 미확인',
            'url': 'https://example.com/recent',
            'category': 'life-food',
            'prize_name': '',
            'first_seen': '2026-12-20',
            'merged_guids': <String>[],
            'search_tags': <String>[],
            'tags': <String>[],
            'robots_blocked': false,
          },
        ],
      }),
    );

    expect(events, hasLength(3));
    expect(events[0].category, 'PC/IT');
    expect(events[0].status, 'complete');
    expect(events[1].prizeName, isNull);
    expect(events[1].status, 'robots_blocked');
    expect(events[2].category, '생활·식품');
    expect(events[2].status, 'tracking');

    final today = DateTime(2026, 12, 21);
    // 지난 이벤트는 만료, 최근 발견한 날짜 미확인은 만료가 아니다.
    expect(isExpiredEvent(events[0], const {}, today), isTrue);
    expect(isExpiredEvent(events[2], const {}, today), isFalse);
    // 발견 후 365일이 지나면 날짜 없는 항목도 만료다.
    expect(
      isExpiredEvent(events[2], const {}, DateTime(2027, 1, 10)),
      isFalse,
    );
    expect(
      isExpiredEvent(events[2], const {}, DateTime(2027, 12, 22)),
      isTrue,
    );
  });

  test('RSS에 없는 아카이브 항목을 합치고 같은 guid는 RSS를 우선한다', () {
    PrizeEvent event(String id, String title, {String? prize}) => PrizeEvent(
          id: id,
          title: title,
          link: 'https://example.com/$id',
          category: '기타',
          eventName: title,
          prizeName: prize,
          endDate: DateTime(2026, 12, 24),
          status: 'complete',
        );

    final merged = mergeArchiveEvents(
      [event('a:1', 'RSS 제목', prize: '상품권')],
      [
        event('a:1', '아카이브 제목', prize: '상품권'),
        event('a:2', '아카이브에만 있는 이벤트'),
      ],
    );

    expect(merged.map((e) => e.id), containsAll(['a:1', 'a:2']));
    expect(merged.firstWhere((e) => e.id == 'a:1').title, 'RSS 제목');
    // 경품명 없는 아카이브 항목도 목록 필터에서 숨기지 않는다.
    final filtered = filterListEvents(
      events: merged,
      feedIds: const {'a:1'},
      favoriteIds: const {},
      query: '',
      category: null,
      favoritesOnly: false,
    );
    expect(filtered.filtered.map((e) => e.id), containsAll(['a:1', 'a:2']));
  });

  test('지난 이벤트는 목록 아래로 정렬된다', () {
    PrizeEvent event(String id, DateTime end) => PrizeEvent(
          id: id,
          title: id,
          link: 'https://example.com/$id',
          category: '기타',
          eventName: id,
          prizeName: '상품권',
          endDate: end,
          status: 'complete',
        );
    final past = event('past', DateTime(2020, 1, 1));
    final future = event('future', DateTime(2999, 1, 1));
    final filtered = filterListEvents(
      events: [past, future],
      feedIds: const {},
      favoriteIds: const {},
      query: '',
      category: null,
      favoritesOnly: false,
    );
    expect(filtered.filtered.first.id, 'future');
    expect(filtered.filtered.last.id, 'past');
  });

  test('표시 범위는 오늘 기준 -365일 ~ +365일이다', () {
    PrizeEvent event(String id, DateTime? end, {DateTime? pub}) => PrizeEvent(
          id: id,
          title: id,
          link: 'https://example.com/$id',
          category: '기타',
          eventName: id,
          prizeName: '상품권',
          endDate: end,
          pubDate: pub,
          status: 'complete',
        );
    final today = DateTime(2026, 12, 21);
    expect(isInArchiveRange(event('past-edge', DateTime(2025, 12, 21)), today),
        isTrue);
    expect(isInArchiveRange(event('past-out', DateTime(2025, 12, 20)), today),
        isFalse);
    expect(isInArchiveRange(event('future-edge', DateTime(2027, 12, 21)), today),
        isTrue);
    expect(isInArchiveRange(event('future-out', DateTime(2027, 12, 22)), today),
        isFalse);
    expect(
        isInArchiveRange(
            event('no-date', null, pub: DateTime(2026, 12, 20)), today),
        isTrue);
  });

  testWidgets('댓글 수 배지는 (2) 형식이고 0개면 표시하지 않는다', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              CommentCountBadge(count: 2),
              CommentCountBadge(count: 0),
            ],
          ),
        ),
      ),
    );
    expect(find.text('(2)'), findsOneWidget);
    expect(find.text('(0)'), findsNothing);
  });

  testWidgets('오늘 날짜는 회색이 아니고 상태 칸 안에 *를 표시한다', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final event = PrizeEvent(
      id: 'test:today-announce',
      title: '오늘 발표 이벤트',
      link: 'https://example.com/today',
      category: '기타',
      eventName: '오늘 발표 이벤트',
      prizeName: '상품권',
      startDate: today.subtract(const Duration(days: 7)),
      endDate: today.subtract(const Duration(days: 1)),
      announceDate: today,
      status: 'complete',
    );
    expect(isPastDate(today, today), isFalse);
    expect(isTodayDate(today, today), isTrue);
    expect(dateDotColor(today, announceColor, today), announceColor);
    // 마감이 어제여도 발표가 오늘이면 만료가 아니다.
    expect(isExpiredEvent(event, const {}, today), isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PeriodSquares(event: event, dimmed: true)),
      ),
    );
    expect(find.text('*'), findsOneWidget);
    final dots = tester.widgetList<SquareDot>(find.byType(SquareDot)).toList();
    expect(dots.last.color, announceColor);
    expect(dots.last.symbol, '*');
  });
}
