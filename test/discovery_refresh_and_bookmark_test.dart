import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_typography.dart';
import 'package:silarah/core/widgets/loaders/silarah_blur_image.dart';
import 'package:silarah/core/widgets/cards/silarah_profile_card.dart';
import 'package:silarah/core/widgets/loaders/silarah_shimmer.dart';

void main() {
  tearDown(() => AppColors.activate(SilarahThemeMode.ivoryEmerald));

  test('filter refresh keeps one stable lazy scroll attachment', () {
    final source = File(
      'lib/features/home/screens/discovery_feed_screen.dart',
    ).readAsStringSync();

    expect(
      'positions.length != 1'.allMatches(source),
      hasLength(greaterThanOrEqualTo(2)),
    );
    expect(
      source,
      isNot(
        contains(
          'if (feedState.status != FeedStatus.refreshing) return carousel;',
        ),
      ),
    );
    expect(
      source,
      contains('if (feedState.status == FeedStatus.refreshing)'),
    );
  });

  test('bios use an upright, readable body font', () {
    expect(AppTypography.bio.fontFamily, 'Inter');
    expect(AppTypography.bio.fontStyle, FontStyle.normal);
    expect(AppTypography.bio.height, greaterThanOrEqualTo(1.45));
  });

  for (final reduce in [true, false]) {
    testWidgets(
        'private card actions stay independent, reduced motion = $reduce',
        (tester) async {
      var view = 0, save = 0, interest = 0;
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduce),
              child: Scaffold(
                  body: SizedBox(
                      width: 365,
                      child: SilarahProfileCard(
                          displayName: 'Sample',
                          age: 28,
                          cityName: 'Mysuru',
                          isPhotoPrivate: true,
                          photoUrl: 'https://invalid.example/protected.jpg',
                          photoCount: 2,
                          onTap: () => view++,
                          onBookmark: () => save++,
                          onSendInterest: () => interest++))))));
      expect(find.byType(SilarahBlurImage), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Private photo')), findsWidgets);
      final switches =
          tester.widgetList<AnimatedSwitcher>(find.byType(AnimatedSwitcher));
      expect(switches.length, greaterThanOrEqualTo(2));
      expect(switches.every((s) => s.duration == Duration.zero), reduce);
      await tester.tap(find.byIcon(Icons.bookmark_outline_rounded));
      await tester.tap(find.text('Send Interest'));
      expect((view, save, interest), (0, 1, 1));
      await tester.tap(find.text('View profile'));
      await tester.pumpAndSettle();
      expect((view, save, interest), (1, 1, 1));
    });
  }

  testWidgets('bookmark control is high contrast and reflects saved state',
      (tester) async {
    AppColors.activate(SilarahThemeMode.ivoryEmerald);

    Future<void> pumpCard({required bool saved}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: SilarahProfileCard(
                  displayName: 'Member',
                  age: 28,
                  cityName: 'Kurnool',
                  isBookmarked: saved,
                  onBookmark: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await pumpCard(saved: false);
    final unsavedIcon = tester.widget<Icon>(
      find.byIcon(Icons.bookmark_outline_rounded),
    );
    expect(unsavedIcon.color, AppColors.pearlWhite);
    expect(find.bySemanticsLabel('Save profile'), findsOneWidget);

    await pumpCard(saved: true);
    final savedIcon = tester.widget<Icon>(
      find.byIcon(Icons.bookmark_rounded),
    );
    expect(savedIcon.color, AppColors.champagneGold);
    expect(find.bySemanticsLabel('Remove saved profile'), findsOneWidget);
  });

  testWidgets('relationship action remains visible and can be disabled',
      (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: SilarahProfileCard(
                displayName: 'Member',
                age: 28,
                cityName: 'Kurnool',
                interestActionLabel: 'Interest Sent',
                isInterestActionEnabled: false,
                onSendInterest: () => tapped = true,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Interest Sent'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    await tester.tap(find.text('Interest Sent'));
    await tester.pump();
    expect(tapped, isFalse);
  });

  testWidgets('only the card action animates while an interest is sending',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: SilarahProfileCard(
                displayName: 'Member',
                age: 28,
                cityName: 'Kurnool',
                interestActionLabel: 'Sending...',
                isInterestActionEnabled: false,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Sending...'), findsOneWidget);
    expect(find.byType(SilarahActivityIndicator), findsOneWidget);
    expect(find.byType(SilarahLinearProgress), findsNothing);
  });

  testWidgets(
      'premium card keeps media copy readable and explains identity trust',
      (tester) async {
    AppColors.activate(SilarahThemeMode.ivoryEmerald);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: SilarahProfileCard(
                displayName: 'Khatun Khatun',
                age: 25,
                cityName: 'Kurnool',
                sect: 'SUNNI',
                deenLevel: 'practicing',
                profession: 'Writer',
                photoCount: 3,
                isVerified: true,
                lastActiveLabel: '23 hr ago',
                previousMatchLabel: 'Previously matched on Jul 18',
                interestActionLabel: 'Send Interest Again',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(Icons.verified_outlined), findsOneWidget);
    expect(find.text('23 hr ago'), findsOneWidget);
    expect(find.text('Previously matched on Jul 18'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('Profile photo verified')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.location_on_outlined), findsOneWidget);
    expect(find.byIcon(Icons.history_rounded), findsOneWidget);

    final displayName =
        tester.widget<Text>(find.textContaining('Khatun Khatun'));
    expect(displayName.style?.color, AppColors.pearlWhite);
    expect(tester.takeException(), isNull);
  });

  for (final mode in SilarahThemeMode.values) {
    testWidgets(
        '${mode.storageValue} keeps the enabled CTA prominent and frame complete',
        (tester) async {
      AppColors.activate(mode);

      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(mode),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: SilarahProfileCard(
                  displayName: 'Member',
                  age: 28,
                  cityName: 'Kurnool',
                  previousMatchLabel: 'Previously matched on Jul 18',
                  interestActionLabel: 'Send Interest Again',
                  onSendInterest: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final frame = tester.widget<Container>(
        find.byKey(const Key('discovery_profile_card_frame')),
      );
      final frameDecoration = frame.decoration! as BoxDecoration;
      final frameBorder = frameDecoration.border! as Border;
      for (final side in [
        frameBorder.top,
        frameBorder.right,
        frameBorder.bottom,
        frameBorder.left,
      ]) {
        expect(side.style, BorderStyle.solid);
        // A hairline frame on every side reads as finish, not a widget outline.
        expect(side.width, 1.0);
      }

      final action = tester.widget<AnimatedContainer>(
        find.byKey(const Key('discovery_interest_action')),
      );
      final actionDecoration = action.decoration! as BoxDecoration;
      expect(actionDecoration.color, AppColors.champagneGold);
      expect(actionDecoration.gradient, isNull);
      expect(actionDecoration.boxShadow, isNull);
      final label = tester.widget<Text>(find.text('Send Interest Again'));
      expect(label.style?.color, AppColors.readableOn(AppColors.champagneGold));
      expect(
          tester
              .getSize(find.byKey(const Key('discovery_interest_action')))
              .height,
          greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    });
  }

  for (final mode in [
    SilarahThemeMode.ivoryEmerald,
    SilarahThemeMode.roseMarigold,
    SilarahThemeMode.oled,
  ]) {
    testWidgets('private photo caption appears once in ${mode.name}',
        (tester) async {
      AppColors.activate(mode);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 640,
                child: SilarahProfileCard(
                  displayName: 'Member',
                  age: 28,
                  cityName: 'Kurnool',
                  photoCount: 1,
                  isPhotoPrivate: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // One centred caption under the placeholder icon, not a second pill.
      expect(find.text('Private photo'), findsOneWidget);
      expect(find.textContaining('visible after acceptance'), findsNothing);
      expect(find.byIcon(Icons.lock_outline_rounded), findsWidgets);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
