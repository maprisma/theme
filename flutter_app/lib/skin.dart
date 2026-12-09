/// App Skins come from the kit (`package:maprisma_ui/skin.dart`); this file
/// keeps the app's `applySkinToTheme` with Maprisma Theme's tweaks (kit
/// README, "App Skins").
library;

import 'package:flutter/material.dart';
import 'package:maprisma_ui/skin.dart';

import 'theme.dart' show Corners, Look;

export 'package:maprisma_ui/skin.dart';

/// Applies a non-native App Skin onto [base]; returns [base] unchanged for `'native'`.
/// Composes cleanly with `withWindowAlpha(theme, alpha)`.
ThemeData applySkinToTheme(ThemeData base, String? skin, {double? radius}) {
  final prev = base.extension<Look>();
  return applySkin(
    base,
    skin,
    radius: radius ?? base.extension<Corners>()?.radius ?? 12,
    controlRadius: base.extension<Corners>()?.control,
    tweaks: SkinTweaks(
      recipe: SkinRecipe.panel,
      inputs: SkinInputs.untouched,
      hoverFocus: true,
      snackBarOnSelection: true,
      onLook: (c) => Look(
        bg: c.background,
        fg: c.foreground,
        accent: c.accent,
        muted: c.muted,
        dim: c.dim,
        selection: c.selection,
        selectionFg: c.selectionForeground,
        red: prev?.red ?? c.error,
      ),
    ),
  );
}
