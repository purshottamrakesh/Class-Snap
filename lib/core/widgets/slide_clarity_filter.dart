import 'package:flutter/material.dart';

/// 3-mode readability filter for photographed whiteboards & lecture slides.
enum SlideClarityMode {
  original('Original', Icons.image_outlined),
  crispContrast('Crisp Contrast', Icons.contrast_rounded),
  darkInvert('Dark Invert', Icons.invert_colors_rounded);

  const SlideClarityMode(this.label, this.icon);
  final String label;
  final IconData icon;

  SlideClarityMode get next =>
      SlideClarityMode.values[(index + 1) % SlideClarityMode.values.length];

  static const ColorFilter _crispMatrix = ColorFilter.matrix(<double>[
    1.32, 0, 0, 0, -32,
    0, 1.32, 0, 0, -32,
    0, 0, 1.32, 0, -32,
    0, 0, 0, 1, 0,
  ]);

  static const ColorFilter _invertMatrix = ColorFilter.matrix(<double>[
    -1, 0, 0, 0, 255,
    0, -1, 0, 0, 255,
    0, 0, -1, 0, 255,
    0, 0, 0, 1, 0,
  ]);

  ColorFilter? get colorFilter => switch (this) {
        SlideClarityMode.original => null,
        SlideClarityMode.crispContrast => _crispMatrix,
        SlideClarityMode.darkInvert => _invertMatrix,
      };

  Widget apply(Widget child) {
    final filter = colorFilter;
    if (filter == null) return child;
    return ColorFiltered(colorFilter: filter, child: child);
  }
}
