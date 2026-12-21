import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;
  final event = PrizeEvent(
    id: 'test:1',
    title: '테스트 이벤트',
    link: 'https://example.com/event',
    category: 'PC/IT',
    eventName: '테스트 이벤트',
    prizeName: '상품권',
    startDate: DateTime(2026, 12, 18),
    endDate: DateTime(2026, 12, 24),
    announceDate: DateTime(2026, 12, 28),
    status: 'complete',
  );

  testWidgets('목록 표 헤더와 행이 레이아웃 오류 없이 그려진다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchView(
            events: [event],
            filteredEvents: [event],
            isSimilar: false,
            recommendations: const [],
            query: '',
            category: null,
            favoritesOnly: false,
            onQueryChanged: (_) {},
            onCategoryChanged: (_) {},
            onFavoritesOnlyChanged: (_) {},
            feedIds: {event.id},
            favoriteIds: const {},
            isLoggedIn: false,
            onToggleFavorite: (_) {},
            onRefresh: () async {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('이벤트명'), findsOneWidget);
    expect(find.text('조회'), findsOneWidget);
    expect(find.text('즐겨찾기'), findsOneWidget);
    expect(find.text('상태'), findsOneWidget);
    expect(find.text('테스트 이벤트'), findsOneWidget);
    // 이벤트명 아래 작은 글씨에는 수집 출처와 카테고리가 둘 다 나온다.
    expect(find.text('웹 수집 · PC/IT'), findsOneWidget);
    // 카테고리 필터 칩은 그대로 유지된다.
    expect(find.text('PC/IT'), findsOneWidget);
  });

  testWidgets('즐겨찾기 표 헤더와 행이 레이아웃 오류 없이 그려진다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FavoritesView(
            events: [event],
            feedIds: {event.id},
            favoriteIds: {event.id},
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onRefresh: () async {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('이벤트명'), findsOneWidget);
    expect(find.text('상태'), findsOneWidget);
    expect(find.text('테스트 이벤트'), findsOneWidget);
  });
}
