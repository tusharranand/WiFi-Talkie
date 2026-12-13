// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:test_application_1/main.dart';

void main() {
  testWidgets('shows network details screen', (WidgetTester tester) async {
    await tester.pumpWidget(const NetworkDetailsApp());

    expect(find.text('Wi-Fi Talkie'), findsOneWidget);
    expect(find.text('Android device connection'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('rename dialog can open and close', (WidgetTester tester) async {
    await tester.pumpWidget(const NetworkDetailsApp());
    await tester.tap(find.byIcon(Icons.badge_outlined));
    await tester.pump();

    expect(find.text('Name this device'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();

    expect(find.text('Name this device'), findsNothing);
  });
}
