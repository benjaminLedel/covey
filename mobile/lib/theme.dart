// THESIS: Five places — Team, Conversations, Tasks, Knowledge,
// Administration — and a floating glass capsule between them; capture is always one thumb away. Refuses the stock Material
// app — centred bars, grey list tiles, a bottom navigation strip.
// OWN-WORLD: the 2027 design (#864). A white page (dark #1c1c1b) carrying
// softly filled cards (#f6f5f3, dark #2a2a28): fills instead of strokes,
// hairlines only inside a list. The platform's own typeface carries every
// word on a steep scale (34 bold titles, 17 body). Ink is the accent: it
// fills what commits (save, send, connect) and writes what starts things (+,
// new, summarise). Orange says one thing only — an agent is waiting for the
// person. The birds are the only other colour: a place that belongs to an
// agent takes its tint from the plumage.
// STORY: open the app, see who waits and who works, answer or capture.
// FIRST VIEWPORT: large left-aligned title with the waiting count beneath;
// waiting questions as full-width cards led by a bird; departments as filled
// groups of bird, name, role, state in words; the capsule floating over the
// content, a round + beside it.
// FORM: "Räume" (Arc spaces + iOS 26 tab capsule), 3rd of 7, seed ed24bc94.
// FINISH: unreviewed and undocumented is unfinished; this build ends with the
// finish review, the verdict, DESIGN.md, and every shipping raster carrying
// its provenance
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// The control plane's design language (web/src/styles.css, the 2027 design
/// of #864): a white page and warm neutral fills on it, separated by tone
/// rather than by strokes; the system typeface; ink as the accent; one orange
/// for "an agent is asking you". The values are the web's tokens, light and
/// dark, so both appearances are the ones already measured for contrast.
class CoveyColors extends ThemeExtension<CoveyColors> {
  const CoveyColors({
    required this.surface0,
    required this.surface1,
    required this.surface2,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.borderStrong,
    required this.hairline,
    required this.fill,
    required this.fill2,
    required this.textAccent,
    required this.bgAccent,
    required this.accentSolid,
    required this.onAccent,
    required this.textWait,
    required this.bgWait,
    required this.fillWait,
    required this.onWait,
    required this.signal,
    required this.textDanger,
    required this.textSuccess,
    required this.glass,
    required this.shadow,
  });

  /// The page (0), the pressed-in surface (1) and the card or sheet (2).
  final Color surface0, surface1, surface2;
  final Color textPrimary, textSecondary, textMuted;

  /// The web's --border (a line inside a list) and --border-strong (a drag
  /// handle, a focused field, a quote's bar).
  final Color hairline, borderStrong;

  /// A resting control or field, and its selected or pressed state. Both are
  /// translucent, so they hold on the page and on a card alike.
  final Color fill, fill2;

  /// Ink. The accent is no colour of its own any more: [textAccent] is the
  /// text colour and [bgAccent] the stronger fill.
  final Color textAccent, bgAccent;

  /// The filled primary button and what stands on it.
  final Color accentSolid, onAccent;

  /// "An agent is waiting for you": text and wash, the filled button with
  /// its label, and the dot.
  final Color textWait, bgWait, fillWait, onWait, signal;
  final Color textDanger, textSuccess;

  /// The capsule's fill under its blur — the surface, let through.
  final Color glass;
  final Color shadow;

  /// The glyph on a bird's plumage (web --on-feder): the plumage is light in
  /// both appearances, so the ink on it does not turn.
  static const onPlumage = Color(0xFF1C1B1A);

  static const light = CoveyColors(
    surface0: Color(0xFFFFFFFF),
    surface1: Color(0xFFECEAE7),
    surface2: Color(0xFFF6F5F3),
    textPrimary: Color(0xFF1C1B1A),
    textSecondary: Color(0xFF575552),
    textMuted: Color(0xFF686561),
    hairline: Color(0x213C3832),
    borderStrong: Color(0x423C3832),
    fill: Color(0x1F78746C),
    fill2: Color(0x3378746C),
    textAccent: Color(0xFF1C1B1A),
    bgAccent: Color(0x3378746C),
    accentSolid: Color(0xFF1C1B1A),
    onAccent: Color(0xFFFFFFFF),
    textWait: Color(0xFFA84A00),
    bgWait: Color(0xFFFDF1E2),
    fillWait: Color(0xFFC25100),
    onWait: Color(0xFFFFFFFF),
    signal: Color(0xFFFF9500),
    textDanger: Color(0xFFC4001A),
    textSuccess: Color(0xFF1A7431),
    glass: Color(0xCCF6F5F3),
    shadow: Color(0x24000000),
  );

  static const dark = CoveyColors(
    surface0: Color(0xFF1C1C1B),
    surface1: Color(0xFF333331),
    surface2: Color(0xFF2A2A28),
    textPrimary: Color(0xFFF5F4F2),
    textSecondary: Color(0xFFB2B0AC),
    textMuted: Color(0xFFA09D98),
    hairline: Color(0x1FFFFCF6),
    borderStrong: Color(0x38FFFCF6),
    fill: Color(0x3D88847C),
    fill2: Color(0x5C88847C),
    textAccent: Color(0xFFF5F4F2),
    bgAccent: Color(0x5C88847C),
    accentSolid: Color(0xFFF5F4F2),
    onAccent: Color(0xFF1C1B1A),
    textWait: Color(0xFFFF9F0A),
    bgWait: Color(0xFF3A2A12),
    fillWait: Color(0xFFFF9F0A),
    onWait: Color(0xFF1D1D1F),
    signal: Color(0xFFFF9F0A),
    textDanger: Color(0xFFFF6961),
    textSuccess: Color(0xFF30D158),
    glass: Color(0xCC2A2A28),
    shadow: Color(0x66000000),
  );

  /// The light colours where one column fills the screen: white cards on the
  /// warm grey, as the platform's own grouped lists have it. In the dark the
  /// page and its cards stand that way already.
  static final lightGrouped = CoveyColors(
    surface0: light.surface2,
    surface1: light.surface1,
    surface2: light.surface0,
    textPrimary: light.textPrimary,
    textSecondary: light.textSecondary,
    textMuted: light.textMuted,
    hairline: light.hairline,
    borderStrong: light.borderStrong,
    fill: light.fill,
    fill2: light.fill2,
    textAccent: light.textAccent,
    bgAccent: light.bgAccent,
    accentSolid: light.accentSolid,
    onAccent: light.onAccent,
    textWait: light.textWait,
    bgWait: light.bgWait,
    fillWait: light.fillWait,
    onWait: light.onWait,
    signal: light.signal,
    textDanger: light.textDanger,
    textSuccess: light.textSuccess,
    glass: const Color(0xD9FFFFFF),
    shadow: light.shadow,
  );

  @override
  CoveyColors copyWith() => this;

  @override
  CoveyColors lerp(CoveyColors? other, double t) => t < 0.5 || other == null ? this : other;
}

/// The type scale: steep on purpose. A title is a title at 34 bold, the body
/// reads at 17, secondary lines drop to 15 and captions to 13 — four steps
/// the eye can tell apart without reading. No family is named: the text is
/// set in the platform's own typeface (San Francisco, Roboto, Segoe UI), as
/// the web's `system-ui` does, and nothing is bundled.
TextTheme _type(CoveyColors c) {
  TextStyle s(double size, FontWeight w, {double spacing = 0, double height = 1.3, Color? color}) =>
      TextStyle(fontSize: size, fontWeight: w, letterSpacing: spacing, height: height, color: color ?? c.textPrimary);
  return TextTheme(
    // The large title of a space.
    headlineMedium: s(34, FontWeight.w700, spacing: -0.4, height: 1.12),
    // The title of a detail screen, and a note's heading.
    headlineSmall: s(26, FontWeight.w700, spacing: -0.3, height: 1.18),
    // Section titles inside a space.
    titleLarge: s(20, FontWeight.w600, spacing: -0.2, height: 1.25),
    // A row's name, a card's lead line, the collapsed bar title.
    titleMedium: s(17, FontWeight.w600, spacing: -0.2),
    titleSmall: s(15, FontWeight.w600, spacing: -0.1),
    bodyLarge: s(17, FontWeight.w400, spacing: -0.2, height: 1.42),
    bodyMedium: s(15, FontWeight.w400, spacing: -0.1, height: 1.4, color: c.textSecondary),
    bodySmall: s(13, FontWeight.w400, height: 1.35, color: c.textMuted),
    labelLarge: s(15, FontWeight.w600, spacing: -0.1),
    labelMedium: s(13, FontWeight.w600),
    labelSmall: s(12, FontWeight.w500, color: c.textMuted),
  );
}

/// The appearance for a window [width] points wide: grouped where there is
/// one column, the white page beside a sidebar.
ThemeData coveyThemeFor(Brightness b, double width) =>
    b == Brightness.light && width < 920 ? _grouped : (b == Brightness.light ? _light : _dark);

final _light = coveyTheme(Brightness.light);
final _dark = coveyTheme(Brightness.dark);
final _grouped = coveyTheme(Brightness.light, grouped: true);

ThemeData coveyTheme(Brightness b, {bool grouped = false}) {
  final c = b == Brightness.dark
      ? CoveyColors.dark
      : grouped
      ? CoveyColors.lightGrouped
      : CoveyColors.light;
  // The platform's typography under the scale, so a style handed to a button
  // or a field on its own (not through the text theme) still names the
  // system's family instead of none.
  final platform = Typography.material2021(platform: defaultTargetPlatform);
  final type = (b == Brightness.light ? platform.black : platform.white).merge(_type(c));
  // Seeded with ink, so a Material role nobody set below still comes out
  // neutral instead of in a hue the design does not have.
  final scheme = ColorScheme.fromSeed(seedColor: CoveyColors.light.textPrimary, brightness: b).copyWith(
    primary: c.accentSolid,
    onPrimary: c.onAccent,
    primaryContainer: c.surface1,
    onPrimaryContainer: c.textPrimary,
    secondary: c.textAccent,
    onSecondary: c.onAccent,
    secondaryContainer: c.surface1,
    onSecondaryContainer: c.textPrimary,
    tertiary: c.textWait,
    surface: c.surface0,
    onSurface: c.textPrimary,
    onSurfaceVariant: c.textMuted,
    surfaceContainerLowest: c.surface0,
    surfaceContainerLow: c.surface2,
    surfaceContainer: c.surface2,
    surfaceContainerHigh: c.surface2,
    surfaceContainerHighest: c.surface1,
    surfaceTint: Colors.transparent,
    error: c.textDanger,
    outline: c.borderStrong,
    outlineVariant: c.hairline,
  );
  // Buttons are capsules; a field and a menu keep the 12 pt corner.
  const capsule = StadiumBorder();
  final field = OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none);
  return ThemeData(
    colorScheme: scheme,
    textTheme: type,
    scaffoldBackgroundColor: c.surface0,
    splashFactory: InkSparkle.splashFactory,
    extensions: [c],
    appBarTheme: AppBarTheme(
      backgroundColor: c.surface0,
      foregroundColor: c.textPrimary,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      // No titleTextStyle here: it would also shrink the expanded large
      // title of a space to bar size. Bars take titleLarge, large titles
      // headlineMedium, both from the text theme.
    ),
    dividerTheme: DividerThemeData(color: c.hairline, space: 1, thickness: 0.6),
    listTileTheme: ListTileThemeData(
      titleTextStyle: type.titleMedium,
      subtitleTextStyle: type.bodyMedium,
      minVerticalPadding: 10,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        textStyle: type.labelLarge,
        minimumSize: const Size(44, 50),
        shape: capsule,
        backgroundColor: c.accentSolid,
        foregroundColor: c.onAccent,
      ),
    ),
    // The second button is a fill, not an outline: the widget keeps its
    // name, the stroke is gone.
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        textStyle: type.labelLarge,
        minimumSize: const Size(44, 50),
        shape: capsule,
        foregroundColor: c.textPrimary,
        side: BorderSide.none,
        backgroundColor: c.fill,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: type.labelLarge,
        foregroundColor: c.textAccent,
        minimumSize: const Size(44, 44),
        shape: capsule,
      ),
    ),
    // On is green, as a switch is everywhere else on the platform; ink would
    // read as one more button.
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Color(0xFFFFFFFF)),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? c.textSuccess : c.fill2,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.accentSolid,
      contentTextStyle: type.bodyMedium?.copyWith(color: c.onAccent),
      actionTextColor: c.onAccent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface2,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: type.titleLarge,
      contentTextStyle: type.bodyMedium,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface2,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: c.borderStrong,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surface2,
      surfaceTintColor: Colors.transparent,
      textStyle: type.bodyLarge,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.textAccent,
      selectionColor: c.textAccent.withValues(alpha: 0.2),
      selectionHandleColor: c.textAccent,
    ),
    // A field is a fill without a stroke; focus draws the one line it has.
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.fill,
      hintStyle: type.bodyLarge?.copyWith(color: c.textMuted),
      labelStyle: type.bodyMedium,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: field,
      enabledBorder: field,
      disabledBorder: field,
      focusedBorder: field.copyWith(borderSide: BorderSide(color: c.borderStrong, width: 2)),
      errorBorder: field.copyWith(borderSide: BorderSide(color: c.textDanger, width: 1.4)),
      focusedErrorBorder: field.copyWith(borderSide: BorderSide(color: c.textDanger, width: 2)),
    ),
  );
}

extension CoveyTheme on BuildContext {
  CoveyColors get colors => Theme.of(this).extension<CoveyColors>()!;
  TextTheme get type => Theme.of(this).textTheme;
}
