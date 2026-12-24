import 'package:flutter/services.dart';

/// System bar styling for Silarah's edge-to-edge window.
///
/// Android's MainActivity draws the app behind transparent status and
/// navigation bars, so this style mainly picks icon brightness. Screens keep
/// their content clear of the bars with SafeArea or MediaQuery padding.
///
/// Flutter 3.44 guards bar colour setters below Android 15. On older
/// phones override FlutterActivity's status scrim and MaterialApp's black
/// navigation bar so the actual theme is visible behind both sets of icons.
///
/// Apply it through [AnnotatedRegion] at the app root, not only through
/// [SystemChrome]: region styles are re-applied after every frame, so they
/// win over MaterialApp's direct call.
abstract final class SilarahSystemBars {
  /// Dark icons on the light themes, light icons on the dark theme.
  static SystemUiOverlayStyle forDarkTheme(bool isDark) {
    final icons = isDark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: const Color(0x00000000),
      statusBarIconBrightness: icons,
      // iOS reads the status bar background brightness, not the icon colour.
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarColor: const Color(0x00000000),
      // Without this, Android 10+ paints a translucent scrim behind
      // three-button navigation and covers the app's own bottom bar.
      systemNavigationBarContrastEnforced: false,
      systemStatusBarContrastEnforced: false,
    );
  }

  /// The white launch canvas shown before the saved theme loads.
  static final SystemUiOverlayStyle launch = forDarkTheme(false);
}
