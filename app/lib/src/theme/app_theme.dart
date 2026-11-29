import 'package:material_ui/material_ui.dart';

/// Material 3 themes tuned for a dense desktop tool.
abstract final class AppTheme {
  static const Color seed = Color(0xFF0E639C);

  /// Monospace stack covering Windows, macOS/iOS, Linux and Android.
  static const String monoFamily = 'Consolas';
  static const List<String> monoFallback = [
    'Cascadia Mono',
    'Menlo',
    'SF Mono',
    'DejaVu Sans Mono',
    'Liberation Mono',
    'Ubuntu Mono',
    'Roboto Mono',
    'Noto Sans Mono',
    'monospace',
    'Courier New',
  ];

  static TextStyle mono(
    BuildContext context, {
    double size = 13,
    Color? color,
  }) => TextStyle(
    fontFamily: monoFamily,
    fontFamilyFallback: monoFallback,
    fontSize: size,
    color: color,
    height: 1.3,
  );

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    final base = ThemeData(
      colorScheme: scheme,
      brightness: brightness,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return base.copyWith(
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 500),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        isDense: true,
        border: OutlineInputBorder(),
      ),
    );
  }
}

/// Extra semantic colors not covered by [ColorScheme].
extension AppColors on ColorScheme {
  /// SSMS-like muted style for NULL cells.
  Color get nullCell => onSurfaceVariant.withValues(alpha: 0.55);

  Color get gridHeader => surfaceContainerHigh;
  Color get gridLine => outlineVariant.withValues(alpha: 0.6);
  Color get gridSelection => primary.withValues(alpha: 0.22);

  Color get success => brightness == Brightness.light
      ? const Color(0xFF1E7D32)
      : const Color(0xFF81C784);
}
