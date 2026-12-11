import 'dart:async';

import 'package:dsh_app/companion/social/social_models.dart';
import 'package:dsh_app/ui/companion/social/porch_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../chat/support/harness.dart';
import 'social_fakes.dart';

void main() {
  Future<FakeSocialController> openWornField(
    WidgetTester tester, {
    String? fieldText,
    String input = '晴天也听黑胶的慢热小鲸鱼。',
  }) async {
    final social = FakeSocialController(sampleSocialState());
    await tester.pumpWidget(
      testApp(
        const Scaffold(body: PorchPage(herName: '鲸鱼娘')),
        overrides: [
          companionSocialProvider.overrideWith(() => social),
          oceanPulseProvider.overrideWith((ref) => Stream.value(const OceanPulse(online: 3, today: 12))),
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final field = find.text(fieldText ?? sampleMyCard.publicPersona).first;
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField).last, input);
    return social;
  }

  Future<void> saveEdit(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, '好了').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('an edit to the worn outfit is published', (tester) async {
    final social = await openWornField(tester);
    await saveEdit(tester);
    expect(social.calls, contains('publish'));
  });

  testWidgets('a draft that arrives while the worn outfit is being edited is kept', (tester) async {
    final social = await openWornField(tester);
    await social.draftCard();
    await saveEdit(tester);
    expect(social.calls, isNot(contains('publish')));
    expect(social.calls, contains('draft'));
  });

  testWidgets('editing outfit tags preserves whole graphemes within the card budget', (tester) async {
    final social = await openWornField(
      tester,
      fieldText: sampleMyCard.tags.first,
      input: 'coffeeandmilk gardeners👩🏽‍🌾 jazz',
    );
    await saveEdit(tester);
    expect(social.calls, contains('publish'));
    expect(social.state.card!.tags, ['coffeeandmil', 'gardeners', 'jazz']);
  });

  testWidgets('a second line edited while the first is still going out keeps the first', (tester) async {
    final social = await openWornField(tester, input: '晴天也听黑胶的慢热小鲸鱼。');
    final held = social.publishGate = Completer<void>();
    await saveEdit(tester);
    expect(find.text('晴天也听黑胶的慢热小鲸鱼。'), findsOneWidget);

    await tester.tap(find.text('“${sampleMyCard.greetingLine}”'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField).last, '进来坐。');
    await saveEdit(tester);
    held.complete();
    await tester.pump();

    expect(social.state.card!.publicPersona, '晴天也听黑胶的慢热小鲸鱼。');
    expect(social.state.card!.greetingLine, '进来坐。');
  });

  testWidgets('her own card offers a way back in once the line about her is cleared', (tester) async {
    final social = await openWornField(tester, input: '');
    await saveEdit(tester);
    expect(social.state.card!.publicPersona, isEmpty);
    await tester.tap(find.text('一句话介绍'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('a private tag is not clipped into something that passes as public', (tester) async {
    final social = await openWornField(tester, fieldText: sampleMyCard.tags.first, input: 'alice@example.org jazz');
    await saveEdit(tester);
    expect(social.state.card!.tags, ['alice@example.org', 'jazz']);
  });
}
