import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../app_theme.dart';
import '../models.dart';

LatLng cowPoint(Cow cow) =>
    LatLng(cow.latestPosition!.latitude, cow.latestPosition!.longitude);

List<List<Cow>> nearbyHerds(Iterable<Cow> cows, DateTime now) {
  const distance = Distance();
  // A provisional field threshold. Each pair must be close so a chain of
  // scattered cows does not become one herd.
  const proximityMetres = 55;
  final fresh = cows.where((cow) {
    final fix = cow.latestPosition;
    return fix != null && fix.isUsable && !fix.isStaleAt(now);
  }).toList()..sort((a, b) => a.id.compareTo(b.id));
  final groups = <List<Cow>>[];
  for (final cow in fresh) {
    final point = cowPoint(cow);
    final group = groups
        .where(
          (g) => g.every(
            (other) => distance(cowPoint(other), point) <= proximityMetres,
          ),
        )
        .firstOrNull;
    if (group == null) {
      groups.add([cow]);
    } else {
      group.add(cow);
    }
  }
  return groups.where((g) => g.length > 1).toList();
}

class HomeHerdPaper extends StatelessWidget {
  const HomeHerdPaper({
    super.key,
    required this.cows,
    required this.onClose,
    required this.onPick,
  });
  final List<Cow> cows;
  final VoidCallback onClose;
  final ValueChanged<Cow> onPick;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.reportPaper,
      elevation: 4,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(7),
        side: const BorderSide(color: AppColors.reportPaperBack),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.groups_outlined,
                  color: AppColors.accent,
                  size: 19,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'この群れ · ${cows.length}頭',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '群れの紙を閉じる',
                  onPressed: onClose,
                  icon: const Icon(Icons.close, size: 17),
                ),
              ],
            ),
            const Divider(height: 1, color: AppColors.line),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 152),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    for (final cow in cows)
                      ActionChip(
                        avatar: const Icon(
                          Icons.circle,
                          color: AppColors.accent,
                          size: 8,
                        ),
                        label: Text(cow.displayName),
                        onPressed: () => onPick(cow),
                        backgroundColor: AppColors.reportPaper,
                        side: const BorderSide(color: AppColors.line),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
