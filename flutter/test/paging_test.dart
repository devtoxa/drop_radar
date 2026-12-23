import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  List<PrizeEvent> events(int count) {
    final today = DateTime.now();
    return [
      for (var i = 0; i < count; i++)
        PrizeEvent(
          id: 'test:paging-$i',
          title: '페이징 이벤트 $i',
          link: 'https://example.com/paging-$i',
          category: 'PC/IT',
          eventName: '페이징 이벤트 $i',
          prizeName: '상품권',
          startDate: today,
          endDate: today.add(Duration(days: i + 1)),
          announceDate: today.add(Duration(days: i + 3)),
          status: 'complete',
        ),
    ];
  }

  testWidgets('목록은 페이지당 5개씩 보여준다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final list = events(7);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchView(
            events: list,
            filteredEvents: list,
            isSimilar: false,
            recommendations: const [],
            query: '',
            category: null,
            favoritesOnly: false,
            onQueryChanged: (_) {},
            onCategoryChanged: (_) {},
            onFavoritesOnlyChanged: (_) {},
            feedIds: list.map((e) => e.id).toSet(),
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
    for (var i = 0; i < 5; i++) {
      expect(find.text('페이징 이벤트 $i'), findsOneWidget);
    }
    expect(find.text('페이징 이벤트 5'), findsNothing);
    expect(find.text('총 7건 · 1-5 / 7'), findsOneWidget);

    await tester.tap(find.byTooltip('다음 페이지'));
    await tester.pump();
    expect(find.text('페이징 이벤트 0'), findsNothing);
    expect(find.text('페이징 이벤트 5'), findsOneWidget);
    expect(find.text('페이징 이벤트 6'), findsOneWidget);
    expect(find.text('총 7건 · 6-7 / 7'), findsOneWidget);
  });

  testWidgets('즐겨찾기는 페이지당 5개씩 보여준다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final list = events(7);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FavoritesView(
            events: list,
            feedIds: list.map((e) => e.id).toSet(),
            favoriteIds: list.map((e) => e.id).toSet(),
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
    // 타임라인과 같은 형식·같은 건수로 총 개수만 표시한다.
    expect(find.text('즐겨찾기'), findsOneWidget);
    expect(find.text('총 7'), findsOneWidget);
    expect(find.textContaining('추적 7 /'), findsNothing);
    expect(find.textContaining('만료'), findsNothing);
    for (var i = 0; i < 5; i++) {
      expect(find.text('페이징 이벤트 $i'), findsOneWidget);
    }
    expect(find.text('페이징 이벤트 5'), findsNothing);
    expect(find.text('1 / 2'), findsOneWidget);

    await tester.tap(find.text('다음'));
    await tester.pump();
    expect(find.text('페이징 이벤트 0'), findsNothing);
    expect(find.text('페이징 이벤트 5'), findsOneWidget);
    expect(find.text('페이징 이벤트 6'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);

    await tester.tap(find.text('이전'));
    await tester.pump();
    expect(find.text('페이징 이벤트 0'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
  });

  testWidgets('타임라인은 페이지당 5개씩 보여준다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final list = events(7);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineView(
            events: list,
            favoriteIds: list.map((e) => e.id).toSet(),
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (var i = 0; i < 5; i++) {
      expect(find.text('페이징 이벤트 $i'), findsOneWidget);
    }
    expect(find.text('페이징 이벤트 5'), findsNothing);
    expect(find.text('1 / 2'), findsOneWidget);

    await tester.tap(find.text('다음'));
    await tester.pump();
    expect(find.text('페이징 이벤트 0'), findsNothing);
    expect(find.text('페이징 이벤트 5'), findsOneWidget);
    expect(find.text('페이징 이벤트 6'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('즐겨찾기·타임라인 검색은 엔터/버튼 때만 실행된다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final list = events(7);

    // 즐겨찾기: 타이핑만으로는 목록이 바뀌지 않고, 검색 버튼을 눌러야 바뀐다.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FavoritesView(
            events: list,
            feedIds: list.map((e) => e.id).toSet(),
            favoriteIds: list.map((e) => e.id).toSet(),
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onRefresh: () async {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), '6');
    await tester.pump();
    expect(find.text('페이징 이벤트 0'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '검색'));
    await tester.pump();
    expect(find.text('페이징 이벤트 6'), findsOneWidget);
    expect(find.text('페이징 이벤트 0'), findsNothing);
    expect(find.text('1 / 2'), findsNothing);

    // 타임라인: 엔터로 검색한다.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineView(
            events: list,
            favoriteIds: list.map((e) => e.id).toSet(),
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), '5');
    await tester.pump();
    expect(find.text('페이징 이벤트 0'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(find.text('페이징 이벤트 5'), findsOneWidget);
    expect(find.text('페이징 이벤트 0'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
