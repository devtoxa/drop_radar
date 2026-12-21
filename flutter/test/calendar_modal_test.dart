import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  testWidgets('캘린더 모달 별을 누르면 상세 이동 없이 즐겨찾기가 해제된다', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final today = DateTime.now();
    PrizeEvent event(String id, String name, String prize) => PrizeEvent(
          id: id,
          title: name,
          link: 'https://example.com/$id',
          category: 'PC/IT',
          eventName: name,
          prizeName: prize,
          startDate: DateTime(today.year, today.month, today.day),
          status: 'complete',
        );
    final events = [
      event('test:calendar-1', '캘린더 이벤트 1', '상품권 1'),
      event('test:calendar-2', '캘린더 이벤트 2', '상품권 2'),
    ];
    final favoriteIds = events.map((e) => e.id).toSet();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => CalendarView(
              events: events,
              favoriteIds: favoriteIds,
              onToggleFavorite: (e) async {
                setState(() => favoriteIds.remove(e.id));
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('${today.day}').first);
    await tester.pumpAndSettle();

    expect(
      find.text(
        '${today.year}년 ${today.month}월 ${today.day}일 즐겨찾기 2건',
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('즐겨찾기 해제'), findsNWidgets(2));

    await tester.tap(find.byTooltip('즐겨찾기 해제').first);
    await tester.pumpAndSettle();

    // 상세페이지로 이동하지 않고 모달 목록만 1건으로 줄어든다.
    expect(
      find.text(
        '${today.year}년 ${today.month}월 ${today.day}일 즐겨찾기 1건',
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('즐겨찾기 해제'), findsOneWidget);
    expect(favoriteIds, {'test:calendar-2'});

    await tester.tap(find.byTooltip('즐겨찾기 해제'));
    await tester.pumpAndSettle();

    // 전부 해제하면 모달이 닫히고 캘린더에도 즐겨찾기가 남지 않는다.
    expect(find.byTooltip('즐겨찾기 해제'), findsNothing);
    expect(favoriteIds, isEmpty);
    expect(
      find.textContaining('즐겨찾기한 이벤트가 없습니다'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
