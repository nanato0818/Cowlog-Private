import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import '../app_theme.dart';

class StartupScreen extends StatefulWidget {
  const StartupScreen({super.key, required this.child, this.ready = true});

  final bool ready;

  final Widget child;

  @override
  State<StartupScreen> createState() => _StartupScreenState();
}

class _StartupScreenState extends State<StartupScreen>
    with SingleTickerProviderStateMixin {
  static const _cowAsset = AssetImage('assets/images/startup_cow.png');
  static const _walkMs = 180;
  static const _waveMs = 1000;
  static const _stepMs = 780;

  Timer? _launchGuard;

  @override
  void initState() {
    super.initState();
    // Keep iOS's matching still visible until the first animated frame is ready.
    if (!WidgetsBinding.instance.firstFrameRasterized && !widget.ready) {
      WidgetsBinding.instance.deferFirstFrame();
      _launchGuard = Timer(const Duration(seconds: 3), _releaseLaunch);
    }
  }

  void _releaseLaunch() {
    if (_launchGuard == null) return;
    _launchGuard!.cancel();
    _launchGuard = null;
    WidgetsBinding.instance.allowFirstFrame();
  }

  late final Ticker _ticker = createTicker(_tick);
  late final ImageStreamListener _listener = ImageStreamListener(
    _onImage,
    onError: (_, _) {
      _releaseLaunch();
      if (mounted) setState(() => _failed = true);
    },
  );
  ImageStream? _stream;
  ImageInfo? _cow;
  int _elapsed = 0;
  int _revealAt = _walkMs;
  bool _reduced = false;
  bool _failed = false;
  bool _done = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_done) return;
    if (_reduced) {
      _ticker.stop();
      if (widget.ready) {
        _done = true;
        _releaseLaunch();
        return;
      }
    }
    if (_stream == null) {
      _stream = _cowAsset.resolve(createLocalImageConfiguration(context));
      _stream!.addListener(_listener);
    }
    if (_cow != null && !_reduced && !_ticker.isActive) _ticker.start();
  }

  @override
  void didUpdateWidget(StartupScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.ready && widget.ready) {
      _revealAt = math.max(_walkMs, _elapsed);
      if (_reduced) {
        _done = true;
        _releaseLaunch();
      }
    }
  }

  void _onImage(ImageInfo frame, bool synchronousCall) {
    if (!mounted || _cow != null || _done) {
      frame.dispose();
      return;
    }
    setState(() => _cow = frame);
    _releaseLaunch();
    if (!_reduced && !_ticker.isActive) _ticker.start();
  }

  void _tick(Duration elapsed) {
    setState(() {
      _elapsed = elapsed.inMilliseconds;
      if (widget.ready && _elapsed >= _revealAt + _waveMs) {
        _ticker.stop();
        _done = true;
      }
    });
  }

  @override
  void dispose() {
    _releaseLaunch();
    _stream?.removeListener(_listener);
    _cow?.dispose();
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final finished = widget.ready && (_reduced || _failed || _done);
    final waveTime = widget.ready
        ? ((_elapsed - _revealAt) / _waveMs).clamp(0.0, 1.0)
        : 0.0;
    final wave = Curves.easeInOutCubic.transform(waveTime);
    final cow = _cow?.image;
    return AbsorbPointer(
      absorbing: !finished,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!finished) ...[
            const AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle.dark,
              child: ColoredBox(color: AppColors.launchBackground),
            ),
            Center(
              child: Semantics(
                label: '読み込み中',
                child: cow == null
                    ? const SizedBox.shrink()
                    : CustomPaint(
                        size: const Size(220, 158),
                        painter: _CowWalkPainter(
                          cow,
                          (_elapsed % _stepMs) / _stepMs,
                        ),
                      ),
              ),
            ),
            if (wave > 0)
              Opacity(
                opacity: wave,
                child: const ColoredBox(color: AppColors.launchBackground),
              ),
          ],
          if (widget.ready)
            ExcludeSemantics(
              excluding: !finished,
              child: ClipPath(
                clipper: _RisingWaveClipper(
                  finished ? 1 : wave,
                  finished ? 1 : waveTime,
                ),
                child: widget.child,
              ),
            ),
        ],
      ),
    );
  }
}

class _CowWalkPainter extends CustomPainter {
  _CowWalkPainter(this.image, this.phase);
  final ui.Image image;
  final double phase;

  // Image coordinates of the cyan collar and tag on the walking cow.
  static const _collar = Rect.fromLTRB(896, 298, 1160, 590);

  // Convert the original cyan collar to the theme red.
  // Each RGB row sums to one so neutral fur and highlights stay neutral.
  static const _collarTint = ColorFilter.matrix([
    -.08,
    .68,
    .40,
    0,
    0,
    .663,
    .337,
    0,
    0,
    0,
    .76,
    0,
    .24,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);

  Path region(List<Offset> points) => Path()..addPolygon(points, true);
  @override
  void paint(Canvas c, Size size) {
    c.scale(size.width / 1536);
    final t = phase * math.pi * 2;
    c.drawOval(
      const Rect.fromLTWH(350, 981, 750, 30),
      Paint()..color = AppColors.ink.withValues(alpha: .12),
    );
    c.save();
    c.translate(0, -math.cos(t * 2) * 10);
    final paint = Paint()..filterQuality = FilterQuality.high;
    void leg(Path mask, Offset pivot, double step) {
      c.save();
      c.translate(pivot.dx, pivot.dy);
      c.rotate(step * .28);
      c.translate(-pivot.dx, -pivot.dy);
      c.clipPath(mask);
      c.drawImage(image, Offset.zero, paint);
      c.restore();
    }

    // The image is composited as a torso and four overlapping leg regions.
    // Upper leg overlap hides the joints while each lower leg swings independently.
    leg(
      region(const [
        Offset(505, 747),
        Offset(657, 747),
        Offset(675, 985),
        Offset(513, 985),
        Offset(482, 795),
      ]),
      const Offset(540, 755),
      math.sin(t + math.pi),
    );
    leg(
      region(const [
        Offset(978, 748),
        Offset(1095, 748),
        Offset(1130, 988),
        Offset(984, 988),
        Offset(944, 803),
      ]),
      const Offset(1007, 755),
      math.sin(t),
    );
    leg(
      region(const [
        Offset(335, 744),
        Offset(507, 744),
        Offset(483, 808),
        Offset(510, 989),
        Offset(337, 989),
      ]),
      const Offset(420, 755),
      math.sin(t),
    );
    leg(
      region(const [
        Offset(816, 744),
        Offset(972, 744),
        Offset(942, 808),
        Offset(986, 990),
        Offset(811, 990),
      ]),
      const Offset(906, 755),
      math.sin(t + math.pi),
    );
    c.save();
    c.clipRect(const Rect.fromLTWH(0, 0, 1536, 779));
    c.save();
    c.clipRect(_collar, clipOp: ui.ClipOp.difference, doAntiAlias: false);
    c.drawImage(image, Offset.zero, paint);
    c.restore();
    c.drawImageRect(
      image,
      _collar,
      _collar,
      Paint()
        ..filterQuality = FilterQuality.high
        ..colorFilter = _collarTint,
    );
    c.restore();
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _CowWalkPainter oldDelegate) =>
      oldDelegate.phase != phase || oldDelegate.image != image;
}

class _RisingWaveClipper extends CustomClipper<Path> {
  const _RisingWaveClipper(this.progress, this.time);
  final double progress;
  final double time;
  @override
  Path getClip(Size size) {
    if (progress >= 1) return Path()..addRect(Offset.zero & size);
    if (progress <= 0) return Path();
    final amplitude = 22 * math.sin(progress * math.pi);
    final waterline = size.height * (1 - progress);
    double wave(double x) =>
        waterline +
        math.sin(x / size.width * math.pi * 3 + time * math.pi * 2) * amplitude;
    final path = Path()..moveTo(0, wave(0));
    for (double x = 4; x < size.width; x += 4) {
      path.lineTo(x, wave(x));
    }
    return path
      ..lineTo(size.width, wave(size.width))
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
  }

  @override
  bool shouldReclip(covariant _RisingWaveClipper oldClipper) =>
      progress != oldClipper.progress || time != oldClipper.time;
}
