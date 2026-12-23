import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../cow_activity_average.dart';
import '../models.dart';
import 'cow_activity_sheet.dart';

class CowAverageActivitySheet extends StatefulWidget {
  const CowAverageActivitySheet({
    super.key,
    required this.cow,
    required this.name,
    required this.load,
  });

  final Cow cow;
  final String name;
  final Stream<CowActivityAverage> Function() load;

  @override
  State<CowAverageActivitySheet> createState() =>
      _CowAverageActivitySheetState();
}

class _CowAverageActivitySheetState extends State<CowAverageActivitySheet> {
  late Stream<CowActivityAverage> _averages = widget.load();

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    heightFactor: .86,
    child: SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 20, end: 10),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'これまでの平均',
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: '閉じる',
                  icon: const Icon(CupertinoIcons.xmark, size: 18),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder<CowActivityAverage>(
              stream: _averages,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('平均を取得できませんでした'),
                        TextButton(
                          onPressed: () =>
                              setState(() => _averages = widget.load()),
                          child: const Text('もう一度読み込む'),
                        ),
                      ],
                    ),
                  );
                }
                final average = snapshot.data;
                if (snapshot.connectionState != ConnectionState.done ||
                    average == null) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 12),
                        Text(
                          (average?.recordedDays ?? 0) == 0
                              ? '平均を集計中'
                              : '${average!.recordedDays}日分を集計中',
                          style: const TextStyle(color: AppColors.muted),
                        ),
                      ],
                    ),
                  );
                }
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: CowAverageActivityReport(
                    cow: widget.cow,
                    name: widget.name,
                    average: average,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
