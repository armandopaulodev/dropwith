// GERADO por tools/design.py a partir de design/tokens.json. Nao editar.
import 'dart:ui';

/// Cores de um tema (escuro ou claro).
class DwColors {
  const DwColors({
    required this.primary,
    required this.primaryHover,
    required this.onPrimary,
    required this.accent,
    required this.accentSoft,
    required this.bg,
    required this.surface,
    required this.elevated,
    required this.border,
    required this.text,
    required this.dim,
    required this.disabled,
    required this.ghost,
    required this.ghostHover,
    required this.scrim,
    required this.success,
    required this.warning,
    required this.error,
  });

  final Color primary;
  final Color primaryHover;
  final Color onPrimary;
  final Color accent;
  final Color accentSoft;
  final Color bg;
  final Color surface;
  final Color elevated;
  final Color border;
  final Color text;
  final Color dim;
  final Color disabled;
  final Color ghost;
  final Color ghostHover;
  final Color scrim;
  final Color success;
  final Color warning;
  final Color error;

  static const dark = DwColors(
    primary: Color(0xFF2563EB),
    primaryHover: Color(0xFF3B82F6),
    onPrimary: Color(0xFFFFFFFF),
    accent: Color(0xFF38BDF8),
    accentSoft: Color(0x2238BDF8),
    bg: Color(0xFF0B1220),
    surface: Color(0xFF131F33),
    elevated: Color(0xFF1C2B42),
    border: Color(0xFF26364D),
    text: Color(0xFFF8FAFC),
    dim: Color(0xFF94A3B8),
    disabled: Color(0xFF64748B),
    ghost: Color(0x14FFFFFF),
    ghostHover: Color(0x26FFFFFF),
    scrim: Color(0xB3050A14),
    success: Color(0xFF22C55E),
    warning: Color(0xFFF59E0B),
    error: Color(0xFFEF4444),
  );
  static const light = DwColors(
    primary: Color(0xFF2563EB),
    primaryHover: Color(0xFF1D4ED8),
    onPrimary: Color(0xFFFFFFFF),
    accent: Color(0xFF0284C7),
    accentSoft: Color(0x1F0284C7),
    bg: Color(0xFFF1F5F9),
    surface: Color(0xFFFFFFFF),
    elevated: Color(0xFFFFFFFF),
    border: Color(0xFFD5DEE9),
    text: Color(0xFF0B1220),
    dim: Color(0xFF475569),
    disabled: Color(0xFF94A3B8),
    ghost: Color(0x0F0B1220),
    ghostHover: Color(0x1F0B1220),
    scrim: Color(0x800B1220),
    success: Color(0xFF16A34A),
    warning: Color(0xFFD97706),
    error: Color(0xFFDC2626),
  );
}

abstract final class DwRadius {
  static const double small = 8;
  static const double medium = 12;
  static const double large = 18;
}

abstract final class DwMotion {
  static const fast = Duration(milliseconds: 150);
  static const normal = Duration(milliseconds: 250);
  static const slow = Duration(milliseconds: 400);
}
