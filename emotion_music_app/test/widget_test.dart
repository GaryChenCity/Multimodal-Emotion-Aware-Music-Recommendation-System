// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter_test/flutter_test.dart';

import 'package:emotion_music_app/main.dart';

void main() {
  testWidgets('EmotionMusicApp smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const EmotionMusicApp());

    expect(find.text('TripleWood 情緒點歌'), findsOneWidget);
    expect(find.text('調整當下情緒：'), findsOneWidget);
    expect(find.text('獲取推薦歌曲'), findsOneWidget);
  });
}
