import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models.dart';

class HomeNotifications extends StatelessWidget {
  const HomeNotifications({
    super.key,
    required this.entries,
    required this.loading,
    required this.onPick,
  });

  final List<({String title, String message, DateTime? at, Cow? cow})> entries;
  final bool loading;
  final ValueChanged<Cow> onPick;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return Center(
        child: Text(
          loading ? '読み込み中' : '通知はありません',
          style: const TextStyle(color: AppColors.muted),
        ),
      );
    }
    return Scrollbar(
      child: ListView.separated(
        padding: EdgeInsets.zero,
        itemCount: entries.length,
        separatorBuilder: (_, _) => const Divider(
          height: 1,
          thickness: .6,
          color: AppColors.line,
          indent: 18,
          endIndent: 18,
        ),
        itemBuilder: (context, index) {
          final entry = entries[index];
          final cow = entry.cow;
          final time = entry.at?.toLocal();
          final title = Text(
            entry.title,
            style: const TextStyle(
              fontSize: 16,
              height: 1.3,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          );
          return InkWell(
            onTap: cow == null ? null : () => onPick(cow),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: title),
                      if (cow != null)
                        const Icon(
                          CupertinoIcons.chevron_right,
                          size: 13,
                          color: AppColors.muted,
                        ),
                    ],
                  ),
                  if (entry.message.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      entry.message,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.45,
                        color: AppColors.ink,
                      ),
                    ),
                  ],
                  if (time != null) ...[
                    const SizedBox(height: 5),
                    Text(
                      '${time.month}/${time.day}  ${TimeOfDay.fromDateTime(time).format(context)}',
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.25,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
