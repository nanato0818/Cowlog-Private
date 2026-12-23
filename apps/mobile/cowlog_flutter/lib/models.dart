bool validCoordinate(double latitude, double longitude) =>
    latitude.isFinite &&
    longitude.isFinite &&
    latitude >= -90 &&
    latitude <= 90 &&
    longitude >= -180 &&
    longitude <= 180;

/// Display appearance only, not a breed/health classification.
enum CowStyle {
  unknown,
  holstein,
  brown,
  black;

  String get label => switch (this) {
    CowStyle.unknown => '未設定',
    CowStyle.holstein => '白黒',
    CowStyle.brown => '茶色',
    CowStyle.black => '黒色',
  };
  static CowStyle fromWire(dynamic value) => switch (value) {
    'holstein' => holstein,
    'brown' => brown,
    'black' => black,
    _ => unknown,
  };
}

enum CowStatus {
  check,
  unknown,
  disconnected,
  insufficient,
  noData,
  locating,
  learning,
  normal,
  pendingAttachment,
}

extension CowStatusLabel on CowStatus {
  String get label => switch (this) {
    CowStatus.check => '要確認',
    CowStatus.unknown => '不明',
    CowStatus.disconnected => '通信途絶',
    CowStatus.insufficient => 'データ不足',
    CowStatus.pendingAttachment => '装着待ち',
    CowStatus.noData => '初回受信待ち',
    CowStatus.locating => '測位待ち',
    CowStatus.learning => '記録中',
    CowStatus.normal => '通常',
  };

  bool get isDataProblem =>
      this == CowStatus.disconnected || this == CowStatus.insufficient;

  static CowStatus fromWire(String value) => switch (value) {
    'check' => CowStatus.check,
    'normal' => CowStatus.normal,
    'disconnected' => CowStatus.disconnected,
    'insufficient' => CowStatus.insufficient,
    'pending_attachment' => CowStatus.pendingAttachment,
    'no_data' => CowStatus.noData,
    'learning' => CowStatus.learning,
    'locating' => CowStatus.locating,
    _ => CowStatus.unknown,
  };
}

DateTime _date(dynamic value) => DateTime.parse(value as String).toLocal();
double? _double(dynamic value) =>
    value == null ? null : (value as num).toDouble();
int? _int(dynamic value) => value == null ? null : (value as num).round();

class FarmNotice {
  const FarmNotice(this.id, this.cowId, this.title, this.comment, this.at);
  final String id, title, comment;
  final String? cowId;
  final DateTime at;
  factory FarmNotice.fromJson(Map<String, dynamic> item) => FarmNotice(
    item['id'] as String,
    item['cow_id'] as String?,
    item['title'] as String,
    item['comment'] as String,
    _date(item['at']),
  );
}

class Dashboard {
  const Dashboard({
    required this.generatedAt,
    required this.cows,
    this.notices,
  });
  final DateTime generatedAt;
  final List<Cow> cows;

  final List<FarmNotice>? notices;

  factory Dashboard.fromJson(Map<String, dynamic> json) => Dashboard(
    generatedAt: _date(json['generated_at']),
    notices: (json['notices'] as List?)
        ?.map((e) => FarmNotice.fromJson(e as Map<String, dynamic>))
        .toList(),
    cows: (json['cows'] as List<dynamic>)
        .map((item) => Cow.fromJson(item as Map<String, dynamic>))
        .toList(),
  );
}

typedef ActivityComparison = ({double ratio, int days});

ActivityComparison? _activityComparison(dynamic json) {
  if (json is! Map) return null;
  final ratio = _double(json['ratio']);
  final days = _int(json['days']);
  if (ratio == null ||
      !ratio.isFinite ||
      ratio < 0 ||
      ratio > 1 ||
      days == null ||
      days < 3 ||
      days > 7) {
    return null;
  }
  return (ratio: ratio, days: days);
}

typedef CheckReason = ({String summary, String detail});

class Cow {
  const Cow({
    required this.id,
    required this.name,
    required this.deviceId,
    required this.status,
    required this.reason,
    this.latestMeasuredAt,
    this.lastReceivedAt,
    this.registeredAt,
    this.recordingStartedAt,
    this.coveredSeconds,
    this.comparableDays,
    this.batteryPercent,
    this.activityRatio,
    this.activityComparison,
    this.gpsReasons = const [],
    this.activityCheck,
    this.latestPosition,
    this.profile,
    this.profileVersion,
    this.hasChart = false,
    this.number,
    this.style = CowStyle.unknown,
  });
  final CowStyle style;
  final CowProfile? profile;
  final int? profileVersion;
  final bool hasChart;
  final String? number;
  String get displayNumber => number ?? profile?.herdNumber ?? name;
  String get displayName {
    final label = name.trim();
    return label.isEmpty || _numberOnly.hasMatch(label) ? displayNumber : label;
  }

  static final _numberOnly = RegExp(r'^[0-9]+$');
  final String id;
  final String name;
  final String? deviceId;
  final CowStatus status;
  final String reason;
  final DateTime? latestMeasuredAt,
      lastReceivedAt,
      registeredAt,
      recordingStartedAt;
  final int? coveredSeconds, comparableDays;
  final int? batteryPercent;
  final double? activityRatio;
  final ActivityComparison? activityComparison;
  final List<CheckReason> gpsReasons;
  final bool? activityCheck;
  final CowPosition? latestPosition;

  factory Cow.fromJson(Map<String, dynamic> json) => Cow(
    profileVersion: _int(json['profile_version']),
    hasChart: json['has_chart'] == true,
    profile: json['profile'] == null
        ? null
        : CowProfile.fromJson(json['profile'] as Map<String, dynamic>),
    number: json['number'] as String?,
    style: CowStyle.fromWire(json['cow_style']),
    id: json['id'] as String,
    name: json['name'] as String,
    deviceId: json['device_id'] as String?,
    status: CowStatusLabel.fromWire(json['status'] as String),
    reason: (json['reason'] as String?) ?? '',
    latestMeasuredAt: json['latest_measured_at'] == null
        ? null
        : _date(json['latest_measured_at']),
    recordingStartedAt: DateTime.tryParse(
      json['recording_started_at'] as String? ?? '',
    ),
    registeredAt: DateTime.tryParse(json['registered_at'] as String? ?? ''),
    lastReceivedAt: DateTime.tryParse(
      json['last_received_at'] as String? ?? '',
    ),
    coveredSeconds: _int(json['covered_seconds_2h']),
    comparableDays: _int(json['comparable_days']),
    batteryPercent: _int(json['battery_percent']),
    activityRatio: _double(json['activity_ratio']),
    activityComparison: _activityComparison(json['activity_comparison']),
    activityCheck: json['activity_check'] as bool?,
    gpsReasons: [
      for (final row in (json['gps_reasons'] as List? ?? const []))
        if (row case {
          'summary': final String summary,
          'detail': final String detail,
        })
          (summary: summary, detail: detail),
    ],
    latestPosition: json['latest_position'] == null
        ? null
        : CowPosition.fromJson(json['latest_position'] as Map<String, dynamic>),
  );
}

class CowPosition {
  const CowPosition({
    required this.latitude,
    required this.longitude,
    required this.measuredAt,
    this.accuracyM,
    this.hdop,
    this.satellites,
  });
  final double latitude;
  final double longitude;
  final DateTime measuredAt;
  final double? accuracyM;
  final double? hdop;
  final int? satellites;

  bool get isUsable =>
      validCoordinate(latitude, longitude) &&
      (accuracyM == null ||
          (accuracyM!.isFinite && accuracyM! >= 0 && accuracyM! <= 100));
  bool isStaleAt(DateTime now) =>
      now.difference(measuredAt) > const Duration(minutes: 15);

  factory CowPosition.fromJson(Map<String, dynamic> json) => CowPosition(
    latitude: (json['latitude'] as num).toDouble(),
    longitude: (json['longitude'] as num).toDouble(),
    measuredAt: _date(json['measured_at']),
    accuracyM: _double(json['accuracy_m']),
    hdop: _double(json['hdop']),
    satellites: _int(json['satellites']),
  );
}

class CowHistory {
  const CowHistory({
    required this.cowId,
    required this.date,
    required this.measurements,
  });
  final String cowId;
  final String date;
  final List<Measurement> measurements;

  factory CowHistory.fromJson(Map<String, dynamic> json) => CowHistory(
    cowId: json['cow_id'] as String,
    date: json['date'] as String,
    measurements: (json['measurements'] as List<dynamic>)
        .map((item) => Measurement.fromJson(item as Map<String, dynamic>))
        .toList(),
  );
}

class Measurement {
  const Measurement({
    required this.measuredAt,
    this.latitude,
    this.longitude,
    this.gpsAccuracyM,
    this.streamId,
    this.hdop,
    this.satellites,
    required this.activitySeconds,
    required this.coverageSeconds,
    required this.intervalSeconds,
  });
  final DateTime measuredAt;
  final double? latitude;
  final double? longitude;
  final double? gpsAccuracyM;
  final int? streamId;
  final double? hdop;
  final int? satellites;
  final int activitySeconds;
  final int coverageSeconds;
  final int intervalSeconds;

  bool get hasUsableCoordinate =>
      latitude != null &&
      longitude != null &&
      validCoordinate(latitude!, longitude!) &&
      (gpsAccuracyM == null ||
          (gpsAccuracyM!.isFinite &&
              gpsAccuracyM! >= 0 &&
              gpsAccuracyM! <= 100));
  double get activityRatio =>
      coverageSeconds == 0 ? 0 : activitySeconds / coverageSeconds;

  factory Measurement.fromJson(Map<String, dynamic> json) => Measurement(
    measuredAt: _date(json['measured_at']),
    latitude: json['track_usable'] == false ? null : _double(json['latitude']),
    longitude: json['track_usable'] == false
        ? null
        : _double(json['longitude']),
    gpsAccuracyM: _double(json['gps_accuracy_m']),
    streamId: _int(json['stream_id']),
    hdop: _double(json['hdop']),
    satellites: _int(json['satellites']),
    activitySeconds: (json['activity_seconds'] as num).round(),
    coverageSeconds: (json['coverage_seconds'] as num).round(),
    intervalSeconds: (json['interval_seconds'] as num).round(),
  );
}

class FarmDate {
  static String format(DateTime value) {
    final local = value.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }
}

class CowProfile {
  const CowProfile({
    required this.herdNumber,
    required this.breed,
    required this.birthDate,
    this.individualNumber,
    this.features,
    this.parity,
    this.lastCalvingDate,
  });
  final String herdNumber;
  final String breed;
  final String birthDate;
  final String? individualNumber;
  final String? features;
  final int? parity;
  final String? lastCalvingDate;
  factory CowProfile.fromJson(Map<String, dynamic> j) => CowProfile(
    herdNumber: j['herd_number'] as String,
    breed: j['breed'] as String,
    birthDate: j['birth_date'] as String,
    individualNumber: j['individual_number'] as String?,
    features: j['features'] as String?,
    parity: _int(j['parity']),
    lastCalvingDate: j['last_calving_date'] as String?,
  );
}

class Collar {
  const Collar({
    required this.deviceId,
    this.number,
    this.lastSeenAt,
    this.style = CowStyle.unknown,
  });
  final CowStyle style;
  final String deviceId;
  final String? number;
  final DateTime? lastSeenAt;
  factory Collar.fromJson(Map<String, dynamic> json) => Collar(
    deviceId: json['device_id'] as String,
    number: json['number'] as String?,
    style: CowStyle.fromWire(json['cow_style']),
    lastSeenAt: json['last_seen_at'] == null
        ? null
        : _date(json['last_seen_at']),
  );
}
