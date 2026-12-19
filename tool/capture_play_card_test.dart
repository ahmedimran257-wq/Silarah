// Render only the supplied offline illustration, never a remote member image.
// Run after rendering demo-portrait.html#w1 into build/qa/tour/illustrated.png.
import 'dart:io';
import 'dart:ui' as ui;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/core/widgets/cards/silarah_profile_card.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

void main() {
  testWidgets('Capture the current Discovery card with fictional data',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    const mode = SilarahThemeMode.ivoryEmerald;
    AppColors.activate(mode);
    const url = 'https://example.invalid/illustration.png';
    const provider =
        CachedNetworkImageProvider(url, maxWidth: 720, maxHeight: 1280);
    final boundary = GlobalKey();
    await tester.runAsync(() async {
      for (final font in ['Inter', 'PlayfairDisplay']) {
        await (FontLoader(font)
              ..addFont(rootBundle.load('assets/fonts/$font.ttf')))
            .load();
      }
      await (FontLoader('MaterialIcons')
            ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
          .load();
      final data = await File('build/qa/tour/illustrated.png').readAsBytes();
      final decoded = await ui.instantiateImageCodec(data);
      final frame = await decoded.getNextFrame();
      decoded.dispose();
      imageCache.putIfAbsent(
          provider,
          () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: frame.image))));
    });
    for (final kind in ['discover', 'private']) {
      final hidden = kind == 'private';
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.forMode(mode),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: RepaintBoundary(
              key: boundary,
              child: Material(
                  type: MaterialType.transparency,
                  child: SilarahProfileCard(
                    key: ValueKey(kind),
                    displayName: hidden ? 'Ibrahim K.' : 'Amina S.',
                    age: hidden ? 29 : 27,
                    cityName: hidden ? 'Bengaluru' : 'Hyderabad',
                    profession: hidden ? 'Architect' : 'Teacher',
                    sect: 'Sunni',
                    deenLevel: 'Practicing',
                    photoUrl: hidden ? null : url,
                    photoCount: 1,
                    isPhotoPrivate: hidden,
                    onTap: () {},
                    onBookmark: () {},
                    onSendInterest: () {},
                  )))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      final layer =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final img = await layer.toImage(pixelRatio: 3);
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        await File('build/qa/tour/en-$kind.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        img.dispose();
      });
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
