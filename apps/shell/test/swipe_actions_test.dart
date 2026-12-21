import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/shared/swipe_actions.dart';

void main() {
  testWidgets('right swipe arms chip; tap commits', (tester) async {
    var committed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SwipeActions(
            right: SwipeAction(
              id: 'play',
              icon: Icons.play_arrow,
              label: 'Play intent',
              color: SwipeActionColors.play,
              onCommit: () => committed = true,
            ),
            child: const SizedBox(
              key: Key('row'),
              width: 400,
              height: 80,
              child: Text('row'),
            ),
          ),
        ),
      ),
    );

    await tester.drag(find.byKey(const Key('row')), const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(committed, isFalse);
    expect(find.byKey(const Key('swipe-confirm-play')), findsOneWidget);

    await tester.tap(find.byKey(const Key('swipe-confirm-play')));
    await tester.pumpAndSettle();
    expect(committed, isTrue);
  });

  testWidgets('destructive: chip tap → 💥, second tap commits', (tester) async {
    var committed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SwipeActions(
            left: SwipeAction(
              id: 'drop',
              icon: Icons.remove_circle_outline,
              label: 'Drop',
              color: SwipeActionColors.drop,
              destructive: true,
              onCommit: () => committed = true,
            ),
            child: const SizedBox(
              key: Key('row'),
              width: 400,
              height: 80,
              child: Text('row'),
            ),
          ),
        ),
      ),
    );

    await tester.drag(find.byKey(const Key('row')), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(committed, isFalse);
    expect(find.byKey(const Key('swipe-confirm-drop')), findsOneWidget);
    expect(find.text('💥'), findsNothing);

    await tester.tap(find.byKey(const Key('swipe-confirm-drop')));
    await tester.pumpAndSettle();
    expect(committed, isFalse);
    expect(find.text('💥'), findsOneWidget);

    await tester.tap(find.byKey(const Key('swipe-confirm-drop')));
    await tester.pumpAndSettle();
    expect(committed, isTrue);
  });

  testWidgets('tap while armed dismisses without commit', (tester) async {
    var committed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SwipeActions(
            left: SwipeAction(
              id: 'reject',
              icon: Icons.delete_outline,
              label: 'Reject',
              color: SwipeActionColors.reject,
              destructive: true,
              onCommit: () => committed = true,
            ),
            child: const SizedBox(
              key: Key('row'),
              width: 400,
              height: 80,
              child: Text('row'),
            ),
          ),
        ),
      ),
    );

    await tester.drag(find.byKey(const Key('row')), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('swipe-confirm-reject')), findsOneWidget);

    await tester.tap(find.byKey(const Key('row')));
    await tester.pumpAndSettle();
    expect(committed, isFalse);
    expect(find.byKey(const Key('swipe-confirm-reject')), findsNothing);
  });
}
