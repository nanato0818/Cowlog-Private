import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'app_theme.dart';

/// Digitized from the supplied 醍醐放牧地図 (令和7年1月).
/// Five independent regions, registered to aerial imagery; not surveyed bounds.
class FarmArea {
  const FarmArea(this.id, this.use, this.points, this.labelPosition);
  final String id;
  final String use;
  final List<LatLng> points;
  final LatLng labelPosition;
}

class FarmMap {
  static const center = LatLng(33.5004, 132.6740);
  static const areas = <FarmArea>[
    FarmArea('1', '放牧地', [
      LatLng(33.50122688, 132.67385236),
      LatLng(33.50118183, 132.67406024),
      LatLng(33.50104910, 132.67431869),
      LatLng(33.50095992, 132.67459533),
      LatLng(33.50094432, 132.67475157),
      LatLng(33.50100138, 132.67492654),
      LatLng(33.50117464, 132.67513842),
      LatLng(33.50124602, 132.67534844),
      LatLng(33.50125861, 132.67564434),
      LatLng(33.50121321, 132.67590439),
      LatLng(33.50124092, 132.67611360),
      LatLng(33.50138577, 132.67622061),
      LatLng(33.50158919, 132.67627652),
      LatLng(33.50139929, 132.67637739),
      LatLng(33.50112217, 132.67645927),
      LatLng(33.50091806, 132.67650770),
      LatLng(33.50065514, 132.67664202),
      LatLng(33.50048037, 132.67665621),
      LatLng(33.50034984, 132.67658425),
      LatLng(33.50029244, 132.67646145),
      LatLng(33.50029336, 132.67632233),
      LatLng(33.50035251, 132.67618427),
      LatLng(33.50051377, 132.67601331),
      LatLng(33.50070402, 132.67586027),
      LatLng(33.50079182, 132.67579231),
      LatLng(33.50061774, 132.67570215),
      LatLng(33.50038544, 132.67561093),
      LatLng(33.50013882, 132.67548467),
      LatLng(33.49984831, 132.67539238),
      LatLng(33.49958702, 132.67528323),
      LatLng(33.49936892, 132.67524445),
      LatLng(33.49917948, 132.67527576),
      LatLng(33.49907701, 132.67536084),
      LatLng(33.49900296, 132.67555080),
      LatLng(33.49887127, 132.67565274),
      LatLng(33.49871105, 132.67566719),
      LatLng(33.49847863, 132.67559336),
      LatLng(33.49827533, 132.67552006),
      LatLng(33.49808657, 132.67544704),
      LatLng(33.49807376, 132.67518592),
      LatLng(33.49809017, 132.67490794),
      LatLng(33.49813580, 132.67461311),
      LatLng(33.49816688, 132.67431801),
      LatLng(33.49816862, 132.67405716),
      LatLng(33.49814102, 132.67383056),
      LatLng(33.49811330, 132.67362134),
      LatLng(33.49801269, 132.67342818),
      LatLng(33.49789694, 132.67332171),
      LatLng(33.49776629, 132.67326713),
      LatLng(33.49766406, 132.67331744),
      LatLng(33.49760433, 132.67354244),
      LatLng(33.49754426, 132.67381961),
      LatLng(33.49751376, 132.67402776),
      LatLng(33.49755638, 132.67418507),
      LatLng(33.49755591, 132.67425463),
      LatLng(33.49739604, 132.67421692),
      LatLng(33.49720752, 132.67410911),
      LatLng(33.49706312, 132.67393254),
      LatLng(33.49693363, 132.67370406),
      LatLng(33.49681881, 132.67345847),
      LatLng(33.49670399, 132.67321287),
      LatLng(33.49657473, 132.67294962),
      LatLng(33.49660477, 132.67281103),
      LatLng(33.49673658, 132.67269170),
      LatLng(33.49694093, 132.67260849),
      LatLng(33.49704340, 132.67252341),
      LatLng(33.49704410, 132.67241907),
      LatLng(33.49695792, 132.67224356),
      LatLng(33.49682797, 132.67208465),
      LatLng(33.49674133, 132.67197871),
      LatLng(33.49678581, 132.67185778),
      LatLng(33.49693229, 132.67172133),
      LatLng(33.49701974, 132.67170554),
      LatLng(33.49712116, 132.67177697),
      LatLng(33.49722189, 132.67195274),
      LatLng(33.49735161, 132.67214643),
      LatLng(33.49751091, 132.67227109),
      LatLng(33.49769978, 132.67232673),
      LatLng(33.49790355, 132.67233047),
      LatLng(33.49813701, 132.67224779),
      LatLng(33.49837059, 132.67214772),
      LatLng(33.49858961, 132.67204738),
      LatLng(33.49876474, 132.67198103),
      LatLng(33.49886651, 132.67200028),
      LatLng(33.49889492, 132.67210516),
      LatLng(33.49883577, 132.67224321),
      LatLng(33.49871817, 132.67241498),
      LatLng(33.49865891, 132.67257042),
      LatLng(33.49868709, 132.67271008),
      LatLng(33.49875906, 132.67283314),
      LatLng(33.49890403, 132.67292276),
      LatLng(33.49909301, 132.67296101),
      LatLng(33.49931157, 132.67293023),
      LatLng(33.49961791, 132.67283150),
      LatLng(33.49980782, 132.67273063),
      LatLng(33.49989585, 132.67262789),
      LatLng(33.49994056, 132.67247218),
      LatLng(33.49991237, 132.67233252),
      LatLng(33.49981118, 132.67222631),
      LatLng(33.49959321, 132.67217014),
      LatLng(33.49938979, 132.67211423),
      LatLng(33.49933215, 132.67202621),
      LatLng(33.49931910, 132.67179988),
      LatLng(33.49933505, 132.67159146),
      LatLng(33.49940817, 132.67154063),
      LatLng(33.49965549, 132.67156255),
      LatLng(33.49987392, 132.67154917),
      LatLng(33.50012159, 132.67151892),
      LatLng(33.50029636, 132.67150474),
      LatLng(33.50033968, 132.67155771),
      LatLng(33.50027995, 132.67178271),
      LatLng(33.50023432, 132.67207754),
      LatLng(33.50020312, 132.67239003),
      LatLng(33.50015760, 132.67266747),
      LatLng(33.50017123, 132.67280686),
      LatLng(33.50024308, 132.67294731),
      LatLng(33.50038770, 132.67308910),
      LatLng(33.50050321, 132.67323036),
      LatLng(33.50056073, 132.67333577),
      LatLng(33.50044313, 132.67350753),
      LatLng(33.50031075, 132.67371381),
      LatLng(33.50026604, 132.67386952),
      LatLng(33.50028002, 132.67395674),
      LatLng(33.50036700, 132.67401051),
      LatLng(33.50057076, 132.67401425),
      LatLng(33.50080387, 132.67398374),
      LatLng(33.50102254, 132.67393557),
      LatLng(33.50116855, 132.67386868),
    ], LatLng(33.49942105, 132.67397577)),
    FarmArea('2', '放牧地', [
      LatLng(33.50254803, 132.67218954),
      LatLng(33.50251753, 132.67239768),
      LatLng(33.50253128, 132.67251968),
      LatLng(33.50263258, 132.67260850),
      LatLng(33.50286510, 132.67266494),
      LatLng(33.50312661, 132.67273931),
      LatLng(33.50321348, 132.67281047),
      LatLng(33.50319834, 132.67289715),
      LatLng(33.50303743, 132.67301595),
      LatLng(33.50294883, 132.67320564),
      LatLng(33.50284521, 132.67346462),
      LatLng(33.50278537, 132.67370701),
      LatLng(33.50272658, 132.67379290),
      LatLng(33.50252258, 132.67382394),
      LatLng(33.50230427, 132.67381994),
      LatLng(33.50210016, 132.67386837),
      LatLng(33.50198372, 132.67386623),
      LatLng(33.50192608, 132.67377822),
      LatLng(33.50188358, 132.67360351),
      LatLng(33.50195681, 132.67353529),
      LatLng(33.50208827, 132.67346813),
      LatLng(33.50217641, 132.67334800),
      LatLng(33.50219235, 132.67313959),
      LatLng(33.50220853, 132.67289639),
      LatLng(33.50223914, 132.67267085),
      LatLng(33.50225521, 132.67244505),
      LatLng(33.50231424, 132.67232439),
      LatLng(33.50241670, 132.67223931),
    ], LatLng(33.50246877, 132.67316205)),
    FarmArea('3', '採草地', [
      LatLng(33.50250763, 132.67606726),
      LatLng(33.50259426, 132.67617320),
      LatLng(33.50252091, 132.67625882),
      LatLng(33.50238922, 132.67636076),
      LatLng(33.50219921, 132.67647902),
      LatLng(33.50202374, 132.67659755),
      LatLng(33.50193630, 132.67661334),
      LatLng(33.50189321, 132.67652559),
      LatLng(33.50189437, 132.67635168),
      LatLng(33.50185140, 132.67624654),
      LatLng(33.50172076, 132.67619197),
      LatLng(33.50150291, 132.67611841),
      LatLng(33.50156205, 132.67598035),
      LatLng(33.50160688, 132.67580725),
      LatLng(33.50169490, 132.67570451),
      LatLng(33.50181180, 132.67563709),
      LatLng(33.50195757, 132.67560498),
      LatLng(33.50208822, 132.67565955),
      LatLng(33.50218952, 132.67574837),
      LatLng(33.50229024, 132.67592414),
      LatLng(33.50240610, 132.67601322),
    ], LatLng(33.50208520, 132.67611169)),
    FarmArea('4', '採草地', [
      LatLng(33.50386732, 132.67517041),
      LatLng(33.50383740, 132.67529160),
      LatLng(33.50373483, 132.67539408),
      LatLng(33.50361747, 132.67553106),
      LatLng(33.50351524, 132.67558136),
      LatLng(33.50341382, 132.67550994),
      LatLng(33.50329843, 132.67535129),
      LatLng(33.50319748, 132.67521030),
      LatLng(33.50316918, 132.67508804),
      LatLng(33.50319910, 132.67496684),
      LatLng(33.50325755, 132.67493313),
      LatLng(33.50340286, 132.67497058),
      LatLng(33.50357728, 132.67500856),
      LatLng(33.50375193, 132.67501176),
      LatLng(33.50382424, 132.67508266),
    ], LatLng(33.50353200, 132.67525122)),
    FarmArea('5', '採草地', [
      LatLng(33.50422050, 132.67241152),
      LatLng(33.50418977, 132.67265445),
      LatLng(33.50415903, 132.67289738),
      LatLng(33.50408510, 132.67306994),
      LatLng(33.50398218, 132.67322458),
      LatLng(33.50387949, 132.67334445),
      LatLng(33.50377703, 132.67342953),
      LatLng(33.50378376, 132.67242090),
      LatLng(33.50385676, 132.67238746),
    ], LatLng(33.50395574, 132.67282408)),
  ];
  // Only used to fit the camera. Do not draw these concatenated points as one polygon.
  static List<LatLng> get boundary =>
      areas.expand((area) => area.points).toList();
  static final bounds = LatLngBounds.fromPoints(boundary);
  static final cameraWindow = _cameraWindow();

  static LatLngBounds _cameraWindow() {
    final height = bounds.north - bounds.south;
    final width = bounds.east - bounds.west;
    return LatLngBounds(
      LatLng(bounds.south - height * .46, bounds.west - width * .15),
      LatLng(bounds.north + height * .18, bounds.east + width * .15),
    );
  }

  static TileLayer tiles(bool aerial) => TileLayer(
    key: ValueKey(aerial),
    urlTemplate: aerial
        ? 'https://cyberjapandata.gsi.go.jp/xyz/seamlessphoto/{z}/{x}/{y}.jpg'
        : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    maxNativeZoom: aerial ? 18 : 19,
    userAgentPackageName: 'jp.ac.yuge.cowlog',
  );

  /// Use a single survey year to avoid a color seam through the pasture.
  static Widget clearAerial() => ColorFiltered(
    colorFilter: const ColorFilter.matrix([
      1.47213,
      -0.30167,
      -0.03045,
      0,
      -1,
      -0.08967,
      1.26013,
      -0.03045,
      0,
      5,
      -0.08967,
      -0.30167,
      1.53135,
      0,
      9,
      0,
      0,
      0,
      1,
      0,
    ]),
    child: TileLayer(
      key: const ValueKey('farm-clear-aerial'),
      urlTemplate:
          'https://cyberjapandata.gsi.go.jp/xyz/nendophoto2018/{z}/{x}/{y}.png',
      fallbackUrl:
          'https://cyberjapandata.gsi.go.jp/xyz/seamlessphoto/{z}/{x}/{y}.jpg',
      maxNativeZoom: 18,
      userAgentPackageName: 'jp.ac.yuge.cowlog',
    ),
  );

  static Polyline routeLine(List<LatLng> points) => Polyline(
    points: points,
    color: AppColors.accent,
    strokeWidth: 5,
    borderColor: AppColors.surface,
    borderStrokeWidth: 2,
  );

  static BoxDecoration routeMarker() => BoxDecoration(
    shape: BoxShape.circle,
    color: AppColors.accent,
    border: Border.all(color: AppColors.surface, width: 3),
    boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 4)],
  );

  static PolygonLayer outline() => PolygonLayer(
    polygons: [
      for (final area in areas)
        Polygon(
          points: area.points,
          color: Colors.transparent,
          borderColor: AppColors.boundary,
          borderStrokeWidth: 3,
        ),
    ],
  );
  static MarkerLayer areaLabels() => MarkerLayer(
    markers: [
      for (final area in areas)
        Marker(
          point: area.labelPosition,
          width: 76,
          height: 24,
          child: IgnorePointer(
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.boundary,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                '区画${area.id} ${area.use}',
                style: const TextStyle(
                  color: Colors.black,
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ),
    ],
  );
  static SimpleAttributionWidget attribution(bool aerial) =>
      SimpleAttributionWidget(
        source: Text(
          aerial ? '出典：国土地理院 全国最新写真' : '© OpenStreetMap contributors',
          style: const TextStyle(fontSize: 10),
        ),
        alignment: Alignment.topLeft,
      );
}
