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
    expect(find.text('참여 수'), findsOneWidget);
    expect(find.text('상태'), findsOneWidget);
    expect(find.text('테스트 이벤트'), findsOneWidget);
    // 이벤트명 아래 작은 글씨에는 수집 출처와 카테고리가 둘 다 나온다.
    expect(find.text('웹 수집 · PC/IT'), findsOneWidget);
    // 카테고리 필터 칩은 그대로 유지된다.
    expect(find.text('PC/IT'), findsOneWidget);
  });

  testWidgets('목록 별 클릭 시 즐겨찾기 수가 바로 바뀐다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var favoriteIds = <String>{};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SearchView(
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
              favoriteIds: favoriteIds,
              isLoggedIn: true,
              onToggleFavorite: (e) => setState(() {
                favoriteIds = favoriteIds.contains(e.id)
                    ? (<String>{}
                      ..addAll(favoriteIds)
                      ..remove(e.id))
                    : {...favoriteIds, e.id};
              }),
              onRefresh: () async {},
              onLogin: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('1'), findsOneWidget); // 페이지 번호만
    await tester.tap(find.byTooltip('즐겨찾기 추가'));
    await tester.pump();
    // 집계 재조회 없이 즐겨찾기 수 컬럼이 0 → 1로 바로 바뀐다.
    expect(find.text('1'), findsNWidgets(2)); // 페이지 번호 + 즐겨찾기 수
    await tester.tap(find.byTooltip('즐겨찾기 삭제'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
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
    expect(find.text('참여 수'), findsOneWidget);
    expect(find.text('상태'), findsOneWidget);
    expect(find.text('테스트 이벤트'), findsOneWidget);
  });

  testWidgets('목록 참여 체크 시 참여 수가 바로 바뀐다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    participationCounts = {};
    participationCountsLoaded = true;
    participatedEventIds.clear();
    addTearDown(() {
      participationCounts = {};
      participationCountsLoaded = false;
      participatedEventIds.clear();
    });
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
            isLoggedIn: true,
            onToggleFavorite: (_) {},
            onRefresh: () async {},
            onLogin: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('1'), findsOneWidget); // 페이지 번호만
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(find.text('1'), findsNWidgets(2)); // 페이지 번호 + 참여 수
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
  });
}
