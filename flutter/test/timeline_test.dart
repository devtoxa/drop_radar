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
      event(
        'test:missing-start',
        '시작 미정',
        end: DateTime(2026, 12, 24),
        announce: DateTime(2026, 12, 28),
      ),
      rangeStart,
      rangeEnd,
    );
    expect(missingStart.first.kind, TimelineSegmentKind.dashed);
    expect(missingStart.first.from, rangeStart);
    expect(missingStart.last.kind, TimelineSegmentKind.solid);

    final missingEnd = timelineSegments(
      event(
        'test:missing-end',
        '마감 미정',
        start: DateTime(2026, 12, 18),
        announce: DateTime(2026, 12, 28),
      ),
      rangeStart,
      rangeEnd,
    );
    expect(missingEnd, hasLength(1));
    expect(missingEnd.single.kind, TimelineSegmentKind.dashed);

    final missingAnnounce = timelineSegments(
      event(
        'test:missing-announce',
        '발표 미정',
        start: DateTime(2026, 12, 18),
        end: DateTime(2026, 12, 24),
      ),
      rangeStart,
      rangeEnd,
    );
    expect(missingAnnounce.last.kind, TimelineSegmentKind.dashed);
    expect(missingAnnounce.last.to, rangeEnd);

    final noDates = timelineSegments(
      event('test:no-dates', '날짜 없음'),
      rangeStart,
      rangeEnd,
    );
    expect(noDates.single.kind, TimelineSegmentKind.dashed);
    expect(noDates.single.from, rangeStart);
    expect(noDates.single.to, rangeEnd);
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
    expect(find.text('점선은 날짜 미확인 구간'), findsOneWidget);

    await tester.tap(find.text('즐겨찾기 타임라인 이벤트'));
    await tester.pumpAndSettle();

    expect(find.text('이벤트 페이지로 이동'), findsOneWidget);
    expect(tester.takeException(), isNull);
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

  test('타임라인 확대 범위는 오늘을 포함해 선택 일수만큼 잡힌다', () {
    final today = DateTime(2026, 12, 21);
    final events = [
      event('test:zoom', '범위 이벤트',
          start: DateTime(2026, 11, 1), announce: DateTime(2027, 3, 1)),
    ];
    for (final zoom in [
      TimelineZoom.week,
      TimelineZoom.twoWeeks,
      TimelineZoom.month,
      TimelineZoom.quarter,
    ]) {
      final range = timelineZoomRange(zoom, events, today);
      expect(range.end.difference(range.start).inDays, zoom.days);
      expect(range.start.isAfter(today), isFalse);
      expect(range.end.isBefore(today), isFalse);
    }
    final all = timelineZoomRange(TimelineZoom.all, events, today);
    expect(all.start.isAfter(DateTime(2026, 11, 1)), isFalse);
    expect(all.end.isBefore(DateTime(2027, 3, 1)), isFalse);
  });

  testWidgets('타임라인 범위 칩을 누르면 날짜 축이 바뀐다', (tester) async {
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
    for (final label in ['1주', '2주', '1개월', '3개월', '전체']) {
      expect(find.text(label), findsOneWidget);
    }
    final monthEnd =
        fmtDate(timelineZoomRange(TimelineZoom.month, [favorite], today).end);
    expect(find.text(monthEnd), findsOneWidget);

    await tester.tap(find.text('1주'));
    await tester.pump();
    final weekEnd =
        fmtDate(timelineZoomRange(TimelineZoom.week, [favorite], today).end);
    expect(find.text(weekEnd), findsOneWidget);
    expect(find.text(monthEnd), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
