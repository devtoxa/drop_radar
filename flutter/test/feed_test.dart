import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  PrizeEvent event(String id, String name, {DateTime? end}) => PrizeEvent(
        id: id,
        title: name,
        link: 'https://example.com/$id',
        category: 'PC/IT',
        eventName: name,
        prizeName: '상품권',
        endDate: end,
        status: 'complete',
      );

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
    expect(find.textContaining('즐겨찾기 피드 이벤트'), findsOneWidget);
    expect(find.textContaining('일반 피드 이벤트'), findsOneWidget);

    await tester.tap(find.text('즐겨찾기'));
    await tester.pump();
    expect(find.textContaining('즐겨찾기 피드 이벤트'), findsOneWidget);
    expect(find.textContaining('일반 피드 이벤트'), findsNothing);

    expect(find.text(' ★'), findsOneWidget);
    await tester.tap(find.text(' ★'));
    await tester.pump();
    expect(toggled, fav.id);
    expect(tester.takeException(), isNull);
  });
}
