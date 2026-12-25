import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('remux overlay shows while remuxBusy is true', (tester) async {
    final remuxBusy = ValueNotifier<bool>(false);
    addTearDown(remuxBusy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) {
          return Stack(
            fit: StackFit.expand,
            children: [
              if (child != null) child,
              ValueListenableBuilder<bool>(
                valueListenable: remuxBusy,
                builder: (context, busy, _) {
                  if (!busy) {
                    return const SizedBox.shrink();
                  }
                  return const AbsorbPointer(
                    child: Material(
                      color: Color(0x88000000),
                      child: Center(
                        child: Card(
                          key: Key('seekable-remux-overlay'),
                          child: Padding(
                            padding: EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircularProgressIndicator(),
                                SizedBox(height: 16),
                                Text('Preparing audio…'),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          );
        },
        home: const Scaffold(body: Text('home')),
      ),
    );

    expect(find.byKey(const Key('seekable-remux-overlay')), findsNothing);

    remuxBusy.value = true;
    await tester.pump();
    expect(find.byKey(const Key('seekable-remux-overlay')), findsOneWidget);
    expect(find.text('Preparing audio…'), findsOneWidget);

    remuxBusy.value = false;
    await tester.pump();
    expect(find.byKey(const Key('seekable-remux-overlay')), findsNothing);
  });
}
