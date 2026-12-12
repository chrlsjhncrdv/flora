import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flora/main.dart';
import 'package:flora/screens/library_screen.dart';
import 'package:flora/widgets/bottom_nav_bar.dart';

void main() {
  testWidgets('App loads SplashScreen first', (WidgetTester tester) async {
    await tester.pumpWidget(const FloraApp());

    // The splash screen's loading copy should be visible on launch.
    expect(find.text('Loading plant database…'), findsOneWidget);
  });

  testWidgets('Library shows only the two real species and no bottom nav',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LibraryScreen()),
    );

    expect(find.text('Cooktown Orchid'), findsOneWidget);
    expect(find.text('Variegated Snake Plant'), findsOneWidget);
    expect(find.text('Pili'), findsNothing);
    expect(find.text('Sample Species 1'), findsNothing);
    expect(find.byType(BottomNavBar), findsNothing);
  });
}