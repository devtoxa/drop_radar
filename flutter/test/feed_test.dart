import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  PrizeEvent event(String id, String name,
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
        status: 'complete',
      );

  test('피드 줄은 오늘 이후 날짜만 종류 순서로 만든다', () {
    final today = DateTime(2026, 12, 21);
    final e = event('test:feed', '피드 이벤트',
        start: DateTime(2026, 12, 20),
        end: DateTime(2026, 12, 22),
        announce: DateTime(2026, 12, 23));
    final entries = buildFeedEntries([e], const {},
        favoritesOnly: false, today: today);
    expect(entries.map((x) => x.kind), [FeedKind.end, FeedKind.announce]);
    expect(
        countUpcomingFavoriteMilestones([e], {e.id}, today), 1);
  });

  testWidgets('피드는 전체/즐겨찾기로 나뉘고 별은 이름 옆에만 붙는다', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = DateTime.now();
    final fav = event('test:fav', '즐겨찾기 피드 이벤트',
        end: today.add(const Duration(days: 1)));
    final other = event('test:other', '일반 피드 이벤트',
        end: today.add(const Duration(days: 1)));
    var favoritesOnly = false;
    String? toggled;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => FeedView(
            events: [fav, other],
            favoriteIds: {fav.id},
            favoritesOnly: favoritesOnly,
            isLoggedIn: true,
            onFavoritesOnlyChanged: (v) => setState(() => favoritesOnly = v),
            onToggleFavorite: (e) => toggled = e.id,
            onLogin: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('피드'), findsOneWidget);
    expect(find.textContaining('즐겨찾기 피드 이벤트 ★'), findsOneWidget);
    expect(find.textContaining('일반 피드 이벤트'), findsOneWidget);
    expect(find.textContaining('--'), findsNothing);
    expect(find.text('마감'), findsNWidgets(2));

    await tester.tap(find.text('즐겨찾기'));
    await tester.pump();
    expect(find.textContaining('즐겨찾기 피드 이벤트 ★'), findsOneWidget);
    expect(find.textContaining('일반 피드 이벤트'), findsNothing);

    await tester.tap(find.byTooltip('즐겨찾기 해제'));
    await tester.pump();
    expect(toggled, fav.id);
    expect(tester.takeException(), isNull);
  });
}
