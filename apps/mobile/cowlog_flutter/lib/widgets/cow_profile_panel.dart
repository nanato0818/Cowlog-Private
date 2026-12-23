import 'package:flutter/cupertino.dart'
    show
        CupertinoIcons,
        CupertinoDatePicker,
        CupertinoDatePickerMode,
        DatePickerDateOrder;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'cow_avatar.dart';
import 'package:flutter/material.dart';

import '../activity_summary.dart';
import '../app_theme.dart';
import '../cow_profile_book.dart';
import '../models.dart';

class CowProfilePanel extends StatefulWidget {
  const CowProfilePanel({super.key, required this.cow, required this.book});

  final Cow cow;
  final CowProfileBook book;

  @override
  State<CowProfilePanel> createState() => _CowProfilePanelState();
}

class _CowProfilePanelState extends State<CowProfilePanel> {
  GlobalKey? _stampedRow;
  DateTime? _savedDate;
  Cow get cow => widget.cow;
  CowProfileBook get book => widget.book;

  Future<void> _openEditor(
    BuildContext context, {
    bool measurement = false,
    CowMeasurementRecord? record,
  }) async {
    final savedDate = await showModalBottomSheet<DateTime>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.surface,
      builder: (_) => _ProfileEditor(
        cow: cow,
        book: book,
        measurement: measurement,
        record: record,
      ),
    );
    if (!mounted || savedDate == null) return;
    final row = GlobalKey();
    setState(() {
      _savedDate = savedDate;
      _stampedRow = row;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = row.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(
          target,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: MediaQuery.disableAnimationsOf(target)
              ? Duration.zero
              : const Duration(milliseconds: 220),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final entry = book.entry(cow.id);
    final latest = <CowMetric, CowMeasurementRecord>{};
    for (final record in entry.records) {
      for (final metric in record.values.keys) {
        latest.putIfAbsent(metric, () => record);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (book.hasLegacy(cow.id))
          OutlinedButton.icon(
            icon: const Icon(Icons.cloud_upload_outlined),
            label: const Text('端末の記録を牧場に共有'),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('この牛の記録を共有しますか？'),
                  content: const Text(
                    'この端末で登録した情報・写真と同じ日付の計測値を優先し、牧場の記録に統合します。ほかの日の記録は残ります。',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('キャンセル'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('共有する'),
                    ),
                  ],
                ),
              );
              if (ok != true || !context.mounted) return;
              try {
                await book.shareLegacy(cow.id);
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        e is FormatException
                            ? e.message
                            : '共有できませんでした。通信状態を確認してください。',
                      ),
                    ),
                  );
                }
              }
            },
          ),
        _SectionTitle(
          title: '基本情報',
          action: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.ink,
              backgroundColor: AppColors.surface,
              side: const BorderSide(color: AppColors.line),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.padded,
              visualDensity: VisualDensity.standard,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              textStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            onPressed: () => _openEditor(context),
            icon: const Icon(CupertinoIcons.pencil, size: 13),
            label: const Text('編集'),
          ),
        ),
        for (final field in CowProfileField.values)
          DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.line)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      field.label,
                      style: const TextStyle(color: AppColors.muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: Text(
                      entry.value(cow, field).isEmpty
                          ? '未登録'
                          : entry.value(cow, field),
                      textAlign: TextAlign.end,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 26),
        _SectionTitle(
          title: '乳量・体の計測',
          action: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.ink,
              foregroundColor: AppColors.onInk,
              minimumSize: const Size(0, 42),
              textStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            onPressed: () => _openEditor(context, measurement: true),
            icon: const Icon(CupertinoIcons.plus, size: 15),
            label: const Text('記録を追加'),
          ),
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, box) {
            final columns = MediaQuery.textScalerOf(context).scale(16) > 25
                ? 1
                : 2;
            const gap = 8.0;
            final width = (box.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final metric in CowMetric.values)
                  SizedBox(
                    width: width,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.surfaceHigh,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(13),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              metric.label,
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppColors.muted,
                              ),
                            ),
                            const SizedBox(height: 4),
                            if (latest[metric] case final record?) ...[
                              Text(
                                metric.format(record.values[metric]!),
                                style: const TextStyle(
                                  fontSize: 23,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: tabularFigures,
                                ),
                              ),
                              Text(
                                FarmDate.format(record.date),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.muted,
                                ),
                              ),
                            ] else ...[
                              const Text(
                                '—',
                                style: TextStyle(
                                  fontSize: 23,
                                  color: AppColors.muted,
                                ),
                              ),
                              const Text(
                                '未記録',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppColors.muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 24),
        const _SectionTitle(title: '過去の記録'),
        if (entry.records.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              '計測記録はまだありません',
              style: TextStyle(color: AppColors.muted),
            ),
          ),
        for (final record in entry.records)
          DecoratedBox(
            key: DateUtils.isSameDay(record.date, _savedDate)
                ? _stampedRow
                : ValueKey(record.date),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.line)),
            ),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              title: DateUtils.isSameDay(record.date, _savedDate)
                  ? _DateImprint(date: FarmDate.format(record.date))
                  : Text(FarmDate.format(record.date)),
              subtitle: Text(
                [
                  for (final metric in CowMetric.values)
                    if (record.values[metric] case final value?)
                      '${metric.label} ${metric.format(value)}',
                ].join('　'),
              ),
              trailing: const Icon(CupertinoIcons.chevron_right, size: 14),
              onTap: () =>
                  _openEditor(context, measurement: true, record: record),
            ),
          ),
      ],
    );
  }
}

class _DateImprint extends StatelessWidget {
  const _DateImprint({required this.date});
  final String date;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 850),
      builder: (context, progress, child) {
        final impact = Curves.easeOutCubic.transform(
          ((progress - .34) / .33).clamp(0, 1),
        );
        final release = ((progress - .67) / .33).clamp(0, 1);
        return Opacity(
          opacity: .3 + .7 * impact,
          child: Transform.translate(
            offset: Offset(0, -5 * (1 - impact)),
            child: Transform.rotate(
              angle: -.045,
              child: Transform.scale(
                scale: 1.15 - .19 * impact + .04 * release,
                child: child,
              ),
            ),
          ),
        );
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.accent),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          child: Text(
            date,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: AppColors.accent,
              letterSpacing: .7,
              fontFeatures: tabularFigures,
            ),
          ),
        ),
      ),
    ),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, this.action});

  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => OverflowBar(
    alignment: MainAxisAlignment.spaceBetween,
    spacing: 8,
    children: [
      Text(
        title,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
      ?action,
    ],
  );
}

class _ProfileEditor extends StatefulWidget {
  const _ProfileEditor({
    required this.cow,
    required this.book,
    required this.measurement,
    this.record,
  });

  final Cow cow;
  final CowProfileBook book;
  final bool measurement;
  final CowMeasurementRecord? record;

  @override
  State<_ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<_ProfileEditor> {
  final _formKey = GlobalKey<FormState>();
  late DateTime _date = widget.record?.date ?? farmToday();
  final _fields = <CowProfileField, String>{};
  final _metrics = <CowMetric, double>{};
  bool _saving = false;
  String? _error;

  static const breeds = ['ホルスタイン種', 'ジャージー種', '黒毛和種', '褐毛和種', '交雑種'];
  late final entry = widget.book.entry(widget.cow.id);
  late final int? originalVersion;
  @override
  void initState() {
    super.initState();
    originalVersion = widget.book.revision(widget.cow.id);
  }

  late String breed = entry.value(widget.cow, CowProfileField.breed);
  late String birth = entry.value(widget.cow, CowProfileField.birthDate);
  late bool customBreed = breed.isNotEmpty && !breeds.contains(breed);
  CowProfileField? opened;
  CowStyle? selectedIcon;
  DateTime wheelDate = farmToday();

  Widget _choiceRow(CowProfileField field, String value) => ListTile(
    enabled: !_saving,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    tileColor: AppColors.surfaceHigh,
    title: Row(
      children: [
        Text(field.label),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value.isEmpty ? '未登録' : value,
            textAlign: TextAlign.end,
            style: const TextStyle(color: AppColors.muted),
          ),
        ),
      ],
    ),
    trailing: Icon(
      opened == field ? CupertinoIcons.chevron_up : CupertinoIcons.chevron_down,
      size: 15,
    ),

    onTap: () {
      FocusScope.of(context).unfocus();
      setState(() {
        opened = opened == field ? null : field;
        if (opened == CowProfileField.birthDate) {
          final date = DateTime.tryParse(birth.replaceAll('/', '-'));
          wheelDate =
              date != null && date.year >= 1 && !date.isAfter(farmToday())
              ? date
              : farmToday();
        }
      });
    },
  );

  List<Widget> _breedInputs() => [
    _choiceRow(CowProfileField.breed, customBreed ? 'その他' : breed),
    if (opened == CowProfileField.breed)
      Material(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final option in ['未登録', ...breeds, 'その他'])
              _breedOption(option),
          ],
        ),
      ),
    if (customBreed)
      TextFormField(
        key: const ValueKey('custom-breed'),
        initialValue: breed == 'その他' ? '' : breed,
        decoration: const InputDecoration(labelText: 'その他の品種名'),
        onChanged: (value) => breed = value,
      ),
  ];

  Widget _breedOption(String option) {
    final selected =
        option == (customBreed ? 'その他' : (breed.isEmpty ? '未登録' : breed));
    return ListTile(
      enabled: !_saving,
      selected: selected,
      selectedTileColor: AppColors.line,
      selectedColor: AppColors.ink,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      minTileHeight: 44,
      title: Text(option),
      titleTextStyle: TextStyle(
        color: AppColors.ink,
        fontSize: 15,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      trailing: selected
          ? const Icon(CupertinoIcons.check_mark, size: 16)
          : null,
      onTap: () => setState(() {
        if (option != 'その他' || !customBreed) {
          breed = option == 'その他' || option == '未登録' ? '' : option;
        }
        customBreed = option == 'その他';
        opened = null;
      }),
    );
  }

  List<Widget> _birthInputs() => [
    _choiceRow(
      CowProfileField.birthDate,
      birth.replaceFirstMapped(
        RegExp(r'^(\d{4})-(\d{2})-(\d{2})$'),
        (m) => '${m[1]}年${int.parse(m[2]!)}月${int.parse(m[3]!)}日',
      ),
    ),
    if (opened == CowProfileField.birthDate) ...[
      Localizations.override(
        context: context,
        locale: const Locale('ja'),
        delegates: const [
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
        ],
        child: SizedBox(
          height: 168,
          child: CupertinoDatePicker(
            mode: CupertinoDatePickerMode.date,
            dateOrder: DatePickerDateOrder.ymd,
            initialDateTime: wheelDate,
            maximumDate: farmToday(),
            onDateTimeChanged: (value) {
              wheelDate = value;
              birth = FarmDate.format(value);
            },
          ),
        ),
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          TextButton(
            onPressed: () => setState(() {
              birth = '';
              opened = null;
            }),
            child: const Text('未登録にする'),
          ),
          TextButton(
            onPressed: () => setState(() {
              birth = FarmDate.format(wheelDate);
              opened = null;
            }),
            child: const Text('決定'),
          ),
        ],
      ),
    ],
  ];

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: farmToday(),
      initialDate: _date,
    );
    if (mounted && date != null) setState(() => _date = date);
  }

  Future<void> _save() async {
    final form = _formKey.currentState!;
    if (_saving || !form.validate()) return;
    if (originalVersion != widget.book.revision(widget.cow.id)) {
      setState(() => _error = '個体情報が更新されました。閉じてから編集し直してください。');
      return;
    }
    _fields.clear();
    _metrics.clear();
    form.save();
    if (widget.measurement && _metrics.isEmpty) {
      setState(() => _error = '計測値を1つ以上入力してください。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (widget.measurement) {
        await widget.book.saveRecord(
          widget.cow.id,
          CowMeasurementRecord(_date, Map.of(_metrics)),
          previous: widget.record,
        );
      } else {
        _fields[CowProfileField.breed] = customBreed && breed.trim().isEmpty
            ? 'その他'
            : breed.trim();
        _fields[CowProfileField.birthDate] = birth;
        await widget.book.saveFields(widget.cow.id, {
          for (final field in _fields.entries)
            if (field.value != field.key.fromCow(widget.cow))
              field.key: field.value,
        }, iconStyle: selectedIcon);
      }
      if (mounted) Navigator.of(context).pop(widget.measurement ? _date : null);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is FormatException
            ? error.message
            : '保存できませんでした。もう一度お試しください。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.book.entry(widget.cow.id);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          4,
          24,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Text(
                widget.measurement
                    ? (widget.record == null ? '記録を追加' : '記録を編集')
                    : '基本情報を編集',
                style: const TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (widget.measurement) ...[
                OutlinedButton.icon(
                  onPressed: _saving ? null : _pickDate,
                  icon: const Icon(CupertinoIcons.calendar, size: 19),
                  label: Text(FarmDate.format(_date)),
                ),
                for (final metric in CowMetric.values)
                  TextFormField(
                    enabled: !_saving,
                    initialValue: widget.record?.values[metric]?.toString(),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: metric.label,
                      suffixText: metric.unit,
                    ),
                    validator: (raw) {
                      final text = raw?.trim() ?? '';
                      if (text.isEmpty) return null;
                      final value = double.tryParse(text);
                      if (value == null ||
                          !value.isFinite ||
                          value < 0 ||
                          (value == 0 && metric != CowMetric.milk)) {
                        return '計測値を確認してください';
                      }
                      return null;
                    },
                    onSaved: (text) {
                      if (double.tryParse(text?.trim() ?? '')
                          case final value?) {
                        _metrics[metric] = value;
                      }
                    },
                  ),
              ] else ...[
                for (final field in CowProfileField.values)
                  if (field == CowProfileField.breed)
                    ..._breedInputs()
                  else if (field == CowProfileField.birthDate)
                    ..._birthInputs()
                  else
                    TextFormField(
                      key: ValueKey(field),
                      enabled: !_saving,
                      initialValue: entry.value(widget.cow, field),
                      maxLines: field == CowProfileField.notes ? 3 : 1,
                      decoration: InputDecoration(labelText: field.label),
                      validator: (value) =>
                          field == CowProfileField.name &&
                              (value?.trim().isEmpty ?? true)
                          ? '名前を入力してください'
                          : null,
                      onSaved: (value) => _fields[field] = value?.trim() ?? '',
                    ),
                Text(
                  widget.book.photoPath(widget.cow.id) == null
                      ? '牛のアイコン'
                      : '写真未使用時のアイコン',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final style in [
                      CowStyle.holstein,
                      CowStyle.brown,
                      CowStyle.black,
                    ])
                      ChoiceChip(
                        label: Text(style.label),
                        labelStyle: const TextStyle(
                          color: AppColors.ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                        shape: const StadiumBorder(),
                        side: BorderSide.none,
                        backgroundColor: AppColors.surfaceHigh,
                        selectedColor: AppColors.line,
                        showCheckmark: true,
                        checkmarkColor: AppColors.ink,
                        avatar: CowAvatar(style: style, size: 26),
                        selected:
                            style ==
                            (selectedIcon ??
                                entry.iconStyle ??
                                widget.cow.style),
                        onSelected: _saving
                            ? null
                            : (_) => setState(() => selectedIcon = style),
                      ),
                  ],
                ),
              ],
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              FilledButton(
                style: widget.measurement
                    ? null
                    : FilledButton.styleFrom(
                        backgroundColor: AppColors.ink,
                        foregroundColor: AppColors.onInk,
                        textStyle: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                onPressed: _saving ? null : _save,
                child: const Text('保存'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
