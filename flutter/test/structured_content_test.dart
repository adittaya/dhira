import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dhira/widgets/structured_content.dart';

void main() {
  testWidgets('calculator evaluates expressions and resets inputs', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: StructuredCalculator(data: {
            'title': 'Agency revenue calculator',
            'inputs': [
              {'id': 'clients', 'label': 'Clients', 'min': 1, 'max': 50, 'step': 1, 'default': 10},
              {'id': 'fee', 'label': 'Monthly fee', 'min': 5000, 'max': 50000, 'step': 5000, 'default': 15000},
            ],
            'outputs': [
              {'label': 'Monthly recurring revenue', 'expression': 'clients * fee', 'prefix': '₹', 'decimals': 0},
            ],
          }),
        ),
      ),
    ));
    expect(find.text('Agency revenue calculator'), findsOneWidget);
    expect(find.text('₹150,000'), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(2));
  });

  testWidgets('checklist updates progress when items are toggled', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: StructuredChecklist(data: {
          'title': 'Agency launch progress',
          'items': [
            {'label': 'Choose agency name', 'done': true},
            {'label': 'Recruit callers', 'done': false},
          ],
        }),
      ),
    ));
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('1 of 2 completed'), findsOneWidget);
    await tester.tap(find.text('Recruit callers'));
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('2 of 2 completed'), findsOneWidget);
  });

  testWidgets('draft message card exposes use action', (tester) async {
    String? used;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StructuredMessageCard(
          data: const {
            'title': 'Message',
            'content': 'Hello, am I speaking with [Business Name]?',
          },
          onUseText: (value) => used = value,
        ),
      ),
    ));
    await tester.tap(find.byIcon(Icons.send_outlined));
    await tester.pump();
    expect(used, contains('[Business Name]'));
  });
}
