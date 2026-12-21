import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  PrizeEvent event(String id, String name,
          {DateTime? start,
          DateTime? end,
          DateTime? announce,
          String status = 'complete'}) =>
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
        status: status,
      );

  test('알림은 즐겨찾기 오늘·내일 일정만 세고 읽은 건 제외한다', () {
    final today = DateTime(2026, 12, 21);
    final e = event('test:noti', '알림 이벤트',
        start: DateTime(2026, 12, 20),
        end: DateTime(2026, 12, 22),
        announce: DateTime(2026, 12, 23));
    final entries =
        buildMilestoneEntries([e], {e.id}, favoritesOnly: true, today: today);
    expect(entries.map((x) => x.kind),
        [MilestoneKind.end, MilestoneKind.announce]);
    expect(countUpcomingFavoriteMilestones([e], {e.id}, today), 1);
    expect(
      countUpcomingFavoriteMilestones([e], {e.id}, today,
          readKeys: {entries.first.key}),
      0,
    );
    // 즐겨찾기가 아니면 알림에 안 들어간다.
    expect(countUpcomingFavoriteMilestones([e], const {}, today), 0);
    expect(event('test:att', '추적중', status: 'tracking').needsAttention, isTrue);
    expect(e.needsAttention, isFalse);
  });

  testWidgets('알림 읽음 표시하면 회색 읽음 상태가 된다', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = DateTime.now();
    final fav = event('test:fav', '즐겨찾기 알림 이벤트',
        end: today.add(const Duration(days: 1)));
    final entries = buildMilestoneEntries([fav], {fav.id},
        favoritesOnly: true,
        today: DateTime(today.year, today.month, today.day));
    final marked = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: NotificationView(
        entries: entries,
        attentionEvents: [event('test:attention', '추적중 알림 이벤트')],
        allEvents: [fav],
        readKeys: const {},
        isLoggedIn: true,
        onSetRead: (key, read) async => marked.add('$key:$read'),
        onLogin: () {},
        onToggleFavorite: (_) {},
      )),
    ));
    await tester.pump();
    expect(find.text('알림'), findsOneWidget);
    expect(find.textContaining('즐겨찾기 알림 이벤트 ★'), findsOneWidget);
    expect(find.byType(Checkbox), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    expect(find.text('확인 필요·추적중'), findsOneWidget);
    expect(find.textContaining('추적중 알림 이벤트 ★'), findsOneWidget);

    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(marked, ['${entries.single.key}:true']);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    final text = tester.widget<Text>(find.textContaining('즐겨찾기 알림 이벤트 ★'));
    expect(text.style?.color, Colors.grey.shade400);
    expect(text.style?.decoration, TextDecoration.lineThrough);

    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(marked.last, '${entries.single.key}:false');
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    expect(tester.takeException(), isNull);
  });
}
