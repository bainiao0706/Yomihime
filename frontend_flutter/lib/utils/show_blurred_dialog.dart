import 'dart:ui';

import 'package:flutter/material.dart';

Future<T?> showBlurredDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double barrierAlpha = 0.28,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: barrierAlpha),
    pageBuilder: (context, animation, secondaryAnimation) => themes.wrap(
      SafeArea(child: Builder(builder: builder)),
    ),
    transitionBuilder: (context, animation, _, child) {
      final sigma = 10.0 * animation.value;
      return Stack(
        fit: StackFit.expand,
        children: [
          if (sigma > 0)
            IgnorePointer(
              child: ClipRect(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          FadeTransition(opacity: animation, child: child),
        ],
      );
    },
  );
}
