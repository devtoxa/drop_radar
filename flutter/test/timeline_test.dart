import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  PrizeEvent event(
    String id,
    String name, {
    DateTime? start,
    DateTime? end,
    DateTime? announce,
  }) =>
      PrizeEvent(
        id: id,
        title: name,
        link: 'https://example.com/$id',
        category: 'PC/IT',
        eventName: name,
        prizeName: '상품권',
        startDate: start,
        endDate: end,
        announceDate: announce,
        status: 'complete',
      );

  PrizeEvent tracking(String id, String name,
          {DateTime? start, DateTime? end, DateTime? announce}) =>
      PrizeEvent(
        id: id,
        title: name,
        link: 'https://example.com/$id',
        category: 'PC/IT',
        eventName: name,
        prizeName: '상품권',
        startDate: start,
        endDate: end,
        announceDate: announce,
        status: 'tracking',
      );

  test('타임라인 구간은 확정 구간 실선, 모르는 영역 점선이다', () {
    final rangeStart = DateTime(2026, 12, 15);
    final rangeEnd = DateTime(2027, 1, 4);

    final complete = timelineSegments(
      event(
        'test:complete',
        '완료 이벤트',
        start: DateTime(2026, 12, 18),
        end: DateTime(2026, 12, 24),
        announce: DateTime(2026, 12, 28),
      ),
      rangeStart,
      rangeEnd,
    );
    expect(complete.map((s) => s.kind), [
      TimelineSegmentKind.solid,
      TimelineSegmentKind.solid,
    ]);

    final missingStart = timelineSegments(
      tracking(
        'test:missing-start',
        '시작 미정',
        end: DateTime(2026, 12, 24),
        announce: DateTime(2026, 12, 28),
      ),
      rangeStart,
      rangeEnd,
      today: DateTime(2026, 12, 15),
    );
    expect(missingStart.first.kind, TimelineSegmentKind.dashed);
    expect(missingStart.first.from, rangeStart);
    expect(missingStart.last.kind, TimelineSegmentKind.solid);

    final missingEnd = timelineSegments(
      tracking(
        'test:missing-end',
        '마감 미정',
        start: DateTime(2026, 12, 18),
        announce: DateTime(2026, 12, 28),
      ),
      rangeStart,
      rangeEnd,
      today: DateTime(2026, 12, 15),
    );
    expect(missingEnd, hasLength(1));
    expect(missingEnd.single.kind, TimelineSegmentKind.dashed);

    final missingAnnounce = timelineSegments(
      tracking(
        'test:missing-announce',
        '발표 미정',
        start: DateTime(2026, 12, 18),
        end: DateTime(2026, 12, 24),
      ),
      rangeStart,
      rangeEnd,
      today: DateTime(2026, 12, 15),
    );
    expect(missingAnnounce.last.kind, TimelineSegmentKind.dashed);
    expect(missingAnnounce.last.to, rangeEnd);

    final noDates = timelineSegments(
      tracking('test:no-dates', '날짜 없음'),
      rangeStart,
      rangeEnd,
      today: DateTime(2026, 12, 15),
    );
    expect(noDates.single.kind, TimelineSegmentKind.dashed);
    expect(noDates.single.from, rangeStart);
    expect(noDates.single.to, rangeEnd);

    // 직접 확인 필요·추적실패(지난 구간)는 점선을 그리지 않는다.
    final directCheck = timelineSegments(
      PrizeEvent(
        id: 'test:direct',
        title: '직접 확인',
        link: 'https://example.com/direct',
        category: 'PC/IT',
        eventName: '직접 확인',
        endDate: DateTime(2026, 12, 24),
        status: 'robots_blocked',
      ),
      rangeStart,
      rangeEnd,
      today: DateTime(2026, 12, 15),
    );
    expect(directCheck, isEmpty);
    final failed = timelineSegments(
      tracking('test:failed', '추적실패',
          start: DateTime(2026, 12, 1), end: DateTime(2026, 12, 5)),
      rangeStart,
      rangeEnd,
      today: DateTime(2026, 12, 15),
    );
    expect(failed.where((s) => s.kind == TimelineSegmentKind.dashed), isEmpty);
  });

  testWidgets('타임라인은 즐겨찾기만 표시하고 행을 누르면 상세로 이동한다', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final today = DateTime.now();
    final favorite = event(
      'test:timeline-favorite',
      '즐겨찾기 타임라인 이벤트',
      start: today.subtract(const Duration(days: 2)),
      end: today.add(const Duration(days: 3)),
      announce: today.add(const Duration(days: 6)),
    );
    final other = event(
      'test:timeline-other',
      '즐겨찾기 아닌 이벤트',
      start: today,
      end: today.add(const Duration(days: 2)),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineView(
            events: [favorite, other],
            favoriteIds: {favorite.id},
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('타임라인'), findsOneWidget);
    expect(find.text('즐겨찾기 타임라인 이벤트'), findsOneWidget);
    expect(find.text('즐겨찾기 아닌 이벤트'), findsNothing);
    expect(find.textContaining('오늘 '), findsOneWidget);
    expect(find.text('점선은 추적중 구간'), findsOneWidget);

    await tester.tap(find.text('즐겨찾기 타임라인 이벤트'));
    await tester.pumpAndSettle();

    expect(find.text('이벤트 페이지로 이동'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('타임라인은 추적/총·누락 건수를 보여주고 날짜 없는 건은 행에서 뺀다',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = DateTime.now();
    final dated = event('test:dated', '날짜 있는 즐겨찾기',
        start: today, end: today.add(const Duration(days: 2)));
    final undated = tracking('test:undated', '날짜 없는 즐겨찾기');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TimelineView(
          events: [dated, undated],
          favoriteIds: {dated.id, undated.id},
          isLoggedIn: true,
          onToggleFavorite: (_) {},
          onLogin: () {},
        ),
      ),
    ));
    await tester.pump();
    expect(find.textContaining('추적 1 / 총 2'), findsOneWidget);
    expect(find.textContaining('누락 1건(날짜 없음)'), findsOneWidget);
    expect(find.text('날짜 있는 즐겨찾기'), findsOneWidget);
    expect(find.text('날짜 없는 즐겨찾기'), findsNothing);
  });

  test('지난 이벤트 판정은 발표일 기준이다', () {
    final today = DateTime(2026, 12, 23);
    // 마감은 지났지만 발표가 남아 있으면 지난 이벤트가 아니다.
    expect(
        isPastEvent(
            event('a', 'a',
                end: DateTime(2026, 12, 20),
                announce: DateTime(2026, 12, 25)),
            today),
        isFalse);
    expect(
        isPastEvent(event('b', 'b', announce: DateTime(2026, 12, 22)), today),
        isTrue);
    expect(isPastEvent(event('c', 'c', end: DateTime(2026, 12, 22)), today),
        isTrue);
    expect(isPastEvent(tracking('d', 'd'), today), isFalse);
  });

  testWidgets('지난 이벤트는 기본 표시되고 숨기기 토글로 숨길 수 있다',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = DateTime.now();
    final past = event('test:past', '지난 즐겨찾기 이벤트',
        start: today.subtract(const Duration(days: 10)),
        end: today.subtract(const Duration(days: 5)),
        announce: today.subtract(const Duration(days: 1)));
    final current = event('test:current', '진행 중 즐겨찾기 이벤트',
        start: today, end: today.add(const Duration(days: 2)));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TimelineView(
          events: [past, current],
          favoriteIds: {past.id, current.id},
          isLoggedIn: true,
          onToggleFavorite: (_) {},
          onLogin: () {},
        ),
      ),
    ));
    await tester.pump();
    // 기본값: 지난 이벤트도 표시
    expect(find.text('지난 이벤트 숨기기'), findsOneWidget);
    expect(find.text('지난 즐겨찾기 이벤트'), findsOneWidget);
    expect(find.textContaining('추적 2 / 총 2'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(find.text('지난 즐겨찾기 이벤트'), findsNothing);
    expect(find.text('진행 중 즐겨찾기 이벤트'), findsOneWidget);
    // 추적·총 건수는 숨김 토글과 무관하다. 추적+누락=총=즐겨찾기 전체.
    expect(find.textContaining('추적 2 / 총 2'), findsOneWidget);
  });

  testWidgets('타임라인은 비로그인과 즐겨찾기 없음 안내를 표시한다', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineView(
            events: const [],
            favoriteIds: const {},
            isLoggedIn: false,
            onToggleFavorite: (_) {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('타임라인은 로그인이 필요합니다.'), findsOneWidget);
    expect(find.text('로그인'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineView(
            events: const [],
            favoriteIds: const {},
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('즐겨찾기한 이벤트가 없습니다.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('타임라인 범위를 바꿔도 오늘은 가운데에 고정된다', () {
    final today = DateTime(2026, 12, 21);
    for (final span in [7, 14, 30, 90, 180, 365]) {
      final range = timelineSpanRange(span, today);
      expect(range.end.difference(today), today.difference(range.start));
      expect(range.end.difference(range.start).inDays, span * 2);
    }
    final all = timelineRange([
      event('test:all', '전체 범위',
          start: DateTime(2026, 11, 1), announce: DateTime(2027, 3, 1)),
    ], today);
    expect(all.end.difference(today), today.difference(all.start));
  });

  testWidgets('타임라인 +/- 버튼으로 날짜 축이 바뀐다', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = DateTime.now();
    final favorite = event(
      'test:zoom-chip',
      '확대 이벤트',
      start: today.subtract(const Duration(days: 1)),
      end: today.add(const Duration(days: 20)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineView(
            events: [favorite],
            favoriteIds: {favorite.id},
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    for (final label in ['지난 1개월', '지난 1주', '1주', '2주', '1개월', '3개월', '전체']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byType(Slider), findsNothing);
    // 기본 구간은 -7~+7일이다.
    final weekEnd = fmtDate(timelineSpanRange(7, today).end);
    expect(find.text(weekEnd), findsOneWidget);
    expect(find.text('-7~+7일'), findsOneWidget);

    await tester.tap(find.byTooltip('범위 확대'));
    await tester.pump();
    await tester.tap(find.byTooltip('범위 확대'));
    await tester.pump();
    final monthEnd = fmtDate(timelineSpanRange(30, today).end);
    expect(find.text(monthEnd), findsOneWidget);
    expect(find.text(weekEnd), findsNothing);
    expect(find.text('-30~+30일'), findsOneWidget);
    // 구간을 넓혀도 오늘은 가운데에 고정된다.
    for (final span in [7, 30, 90, 180, 365]) {
      final r = timelineSpanRange(span, today);
      final day = DateTime(today.year, today.month, today.day);
      expect(r.end.difference(day), day.difference(r.start));
    }
    expect(tester.takeException(), isNull);
  });
}
