import 'package:drop_radar_flutter/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  debugDisableSupabaseLoads = true;

  test('댓글 행을 모델로 변환한다', () {
    final comment = EventComment.fromRow({
      'id': 7,
      'event_id': 'danawa:1',
      'user_id': 'user-1',
      'author_name': '테스터',
      'body': '응모 완료',
      'created_at': '2026-12-21T05:00:00Z',
    });
    expect(comment.id, 7);
    expect(comment.authorName, '테스터');
    expect(comment.body, '응모 완료');
  });

  testWidgets('상세 하단에 댓글과 비로그인 안내가 보인다', (tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const event = PrizeEvent(
      id: 'test:comment',
      title: '댓글 이벤트',
      link: 'https://example.com/comment',
      category: 'PC/IT',
      eventName: '댓글 이벤트',
      prizeName: '상품권',
      status: 'complete',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EventDetailPage(
          event: event,
          allEvents: const [event],
          isFavorite: false,
          onToggleFavorite: (_) {},
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(find.text('댓글 0'), 300);
    expect(find.text('댓글 0'), findsOneWidget);
    expect(find.text('아직 댓글이 없어요.'), findsOneWidget);
    expect(find.text('로그인하면 댓글을 달 수 있어요.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
