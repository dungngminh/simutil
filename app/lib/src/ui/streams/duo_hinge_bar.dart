import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_app/src/ui/design/design.dart';

/// Hinge poses of an iPhone Duo, in degrees.
enum DuoPose {
  closed(0, 'Closed', LucideIcons.smartphone),
  halfOpen(90, 'Half open', LucideIcons.bookOpen),
  open(180, 'Open', LucideIcons.tablet);

  const DuoPose(this.angle, this.label, this.icon);

  final double angle;
  final String label;
  final IconData icon;
}

/// Hinge slider and pose buttons under an iPhone Duo's screen.
class DuoHingeBar extends StatelessWidget {
  const DuoHingeBar({super.key, required this.session});

  /// Height the bar takes under the screen.
  static const height = 36.0;

  final IosSimSession session;

  @override
  Widget build(BuildContext context) {
    final t = SimuTokens.of(context);
    return SizedBox(
      height: height,
      child: ValueListenableBuilder<double>(
        valueListenable: session.hinge,
        builder: (context, angle, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final pose in DuoPose.values)
              SimuIconButton(
                icon: pose.icon,
                tooltip: '${pose.label} (${pose.angle.round()}°)',
                active: angle.round() == pose.angle,
                onPressed: () => session.setHinge(pose.angle),
              ),
            SizedBox(
              width: 160,
              child: SliderTheme(
                data: SliderThemeData(
                  activeTrackColor: t.accent,
                  inactiveTrackColor: t.border,
                  thumbColor: t.accent,
                  overlayShape: SliderComponentShape.noOverlay,
                  trackHeight: 3,
                ),
                child: Slider(
                  value: angle,
                  max: 180,
                  onChanged: session.setHinge,
                  semanticFormatterCallback: (v) => 'Hinge ${v.round()}°',
                ),
              ),
            ),
            SizedBox(
              width: 36,
              child: Text(
                '${angle.round()}°',
                style: t.caption,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
