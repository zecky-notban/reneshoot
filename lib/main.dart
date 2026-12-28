import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations(const [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const RenoShotApp());
}

class RenoShotApp extends StatelessWidget {
  const RenoShotApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Reno Shot',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF061A2E),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFFFB52E),
          brightness: Brightness.dark,
        ),
      ),
      home: const GameScreen(),
    );
  }
}

enum ShotQuality { perfect, good, missShort, missLong }

extension ShotQualityX on ShotQuality {
  bool get isMake => this == ShotQuality.perfect || this == ShotQuality.good;

  int get points {
    switch (this) {
      case ShotQuality.perfect:
        return 2;
      case ShotQuality.good:
        return 1;
      case ShotQuality.missShort:
      case ShotQuality.missLong:
        return 0;
    }
  }
}

class GameScreen extends StatefulWidget {
  const GameScreen({super.key});

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen>
    with TickerProviderStateMixin {
  static const Size _designSize = Size(1600, 900);

  // Every pose is baked onto a common 420x640 canvas with the feet on
  // y = 580 and the body centred on x = 200. He is scaled about that anchor,
  // so he always stands in the same spot on the court.
  static const double _charScale = 0.76;
  static const double _charCanvasWidth = 420;
  static const double _charCanvasHeight = 640;
  static const double _charCanvasCenterX = 200;
  static const double _charCanvasFeetY = 580;
  static const double _charAnchorX = 510;
  static const double _charAnchorY = 822;
  static const double _charWidth = _charCanvasWidth * _charScale;
  static const double _charHeight = _charCanvasHeight * _charScale;
  static const double _charLeft = _charAnchorX - _charCanvasCenterX * _charScale;
  static const double _charTop = _charAnchorY - _charCanvasFeetY * _charScale;

  /// Maps a point measured on the full-size art into the drawn position.
  static Offset _art(double x, double y) => Offset(
    _charAnchorX + (x - _charAnchorX) * _charScale,
    _charAnchorY + (y - _charAnchorY) * _charScale,
  );

  // He holds his own ball in every pose, so the flying ball only exists
  // once a shot is in the air. It leaves his hands from the set pose.
  static final Offset _ballHome = _art(596, 349);
  static final Offset _shotOrigin = _ballHome;
  static const Offset _rim = Offset(1366, 230);
  static const double _ballSize = 78 * _charScale;

  // The sweet spot shrinks and slides as the score climbs.
  static const double _basePerfectPower = 0.76;
  static const double _basePerfectHalf = 0.055;
  static const double _baseGoodHalf = 0.175;
  static const double _minPerfectHalf = 0.030;
  static const double _minGoodHalf = 0.095;
  static const double _baseDrift = 0.012;
  static const double _maxDrift = 0.112;
  static const double _maxDifficultyScore = 18;

  static const String _idleFrame = 'assets/player_idle.png';

  // Gather, lift to the chin, then the set pose overhead.
  static const List<String> _chargeFrames = [
    'assets/player_shoot1.png',
    'assets/player_shoot3.png',
    'assets/player_shoot2.png',
  ];

  static final List<Offset> _chargeBallSpots = [
    _art(590, 572),
    _art(585, 368),
    _art(596, 349),
  ];

  // Scoreboard values.
  int _score = 0;
  int _bestScore = 0;
  int _perfects = 0;
  int _goods = 0;
  int _misses = 0;
  int _streak = 0;

  // Input and round state.
  bool _charging = false;
  bool _shotActive = false;
  bool _awaitingTsunami = false;
  bool _tsunamiActive = false;
  bool _resultApplied = false;
  double _shotPower = 0;
  ShotQuality? _shotQuality;

  // Frozen when the shot leaves his hands, so the flight does not change
  // shape once the score (and with it the difficulty) moves on.
  int _attempts = 0;
  double _shotCenter = _basePerfectPower;
  double _shotPerfectHalf = _basePerfectHalf;
  double _shotGoodHalf = _baseGoodHalf;
  bool _newBest = false;

  // Effects.
  ShotQuality? _fxQuality;

  late final AnimationController _chargeController;
  late final AnimationController _shotController;
  late final AnimationController _fxController;
  late final AnimationController _tsunamiController;
  Timer? _tsunamiTimer;

  bool get _canShoot =>
      !_charging &&
      !_shotActive &&
      !_awaitingTsunami &&
      !_tsunamiActive &&
      mounted;

  @override
  void initState() {
    super.initState();
    _chargeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1250),
    );
    _shotController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1550),
    )
      ..addListener(_handleShotTick)
      ..addStatusListener(_handleShotStatus);
    _fxController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    );
    _tsunamiController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4500),
    )..addStatusListener(_handleTsunamiStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Every pose is swapped in mid-action, so keep them decoded up front.
    for (final frame in <String>[
      _idleFrame,
      ..._chargeFrames,
      'assets/player_shoot4.png',
    ]) {
      precacheImage(AssetImage(frame), context);
    }
  }

  @override
  void dispose() {
    _tsunamiTimer?.cancel();
    _chargeController.dispose();
    _shotController.dispose();
    _fxController.dispose();
    _tsunamiController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Input
  // ---------------------------------------------------------------------------

  void _beginCharge() {
    if (!_canShoot) return;
    setState(() {
      _charging = true;
      _shotQuality = null;
      _resultApplied = false;
      _newBest = false;
    });
    _chargeController
      ..value = 0
      ..repeat(reverse: true);
    HapticFeedback.selectionClick();
  }

  void _releaseShot() {
    if (!_charging) return;
    final power = _chargeController.value;
    _chargeController.stop();
    setState(() {
      _charging = false;
      _shotPower = power;
    });
    _shoot(power);
  }

  void _cancelCharge() {
    if (!_charging) return;
    _chargeController.stop();
    setState(() => _charging = false);
  }

  // ---------------------------------------------------------------------------
  // Shot logic
  // ---------------------------------------------------------------------------

  /// 0 at the start of a run, 1 once the score is high enough.
  double get _difficulty => _clamp01(_score / _maxDifficultyScore);

  double _perfectHalfFor(double difficulty) =>
      _lerp(_basePerfectHalf, _minPerfectHalf, difficulty);

  double _goodHalfFor(double difficulty) =>
      _lerp(_baseGoodHalf, _minGoodHalf, difficulty);

  /// The green window drifts along the meter while the ball is charging.
  double _perfectCenterAt(double charge) {
    final drift = _lerp(_baseDrift, _maxDrift, _difficulty);
    final wobble = math.sin(charge * 5.4 + _attempts * 1.9);
    return _basePerfectPower +
        drift * wobble * _smoothStep(0.0, 0.22, charge);
  }

  ShotQuality _qualityForPower(
    double power, {
    required double center,
    required double perfectHalf,
    required double goodHalf,
  }) {
    final delta = (power - center).abs();
    if (delta <= perfectHalf) return ShotQuality.perfect;
    if (delta <= goodHalf) return ShotQuality.good;
    return power < center ? ShotQuality.missShort : ShotQuality.missLong;
  }

  void _shoot(double power) {
    final difficulty = _difficulty;
    final center = _perfectCenterAt(power);
    final perfectHalf = _perfectHalfFor(difficulty);
    final goodHalf = _goodHalfFor(difficulty);
    final quality = _qualityForPower(
      power,
      center: center,
      perfectHalf: perfectHalf,
      goodHalf: goodHalf,
    );
    setState(() {
      _attempts++;
      _shotCenter = center;
      _shotPerfectHalf = perfectHalf;
      _shotGoodHalf = goodHalf;
      _shotQuality = quality;
      _shotPower = power;
      _shotActive = true;
      _awaitingTsunami = false;
      _resultApplied = false;
    });
    _shotController.forward(from: 0);
    HapticFeedback.mediumImpact();
  }

  void _handleShotTick() {
    if (_resultApplied || !_shotActive) return;
    if (_shotQuality == null || !_shotQuality!.isMake) return;
    if (_shotController.value >= 0.795) {
      _resultApplied = true;
      _applyMake(_shotQuality!);
    }
  }

  void _handleShotStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    final quality = _shotQuality;
    if (quality == null) return;

    if (quality.isMake) {
      setState(() {
        _shotActive = false;
        _shotQuality = null;
        _shotPower = 0;
        _resultApplied = false;
      });
    } else {
      if (!_resultApplied) {
        _resultApplied = true;
        _applyMiss();
      }
      setState(() => _awaitingTsunami = true);
      _tsunamiTimer?.cancel();
      _tsunamiTimer = Timer(const Duration(milliseconds: 620), () {
        if (!mounted) return;
        _startTsunami();
      });
    }
  }

  void _applyMake(ShotQuality quality) {
    final perfect = quality == ShotQuality.perfect;
    setState(() {
      if (perfect) {
        _score += 2;
        _perfects++;
      } else {
        _score += 1;
        _goods++;
      }
      _streak++;
      if (_score > _bestScore) {
        _bestScore = _score;
        _newBest = true;
      }
      _fxQuality = quality;
    });
    _fxController.forward(from: 0);
    HapticFeedback.heavyImpact();
  }

  void _applyMiss() {
    setState(() {
      _misses++;
      _streak = 0;
      _score = 0; // A miss wipes the running score; the best score stays.
      _fxQuality = _shotQuality;
    });
    _fxController.forward(from: 0);
    HapticFeedback.heavyImpact();
  }

  void _startTsunami() {
    if (!mounted) return;
    setState(() {
      _awaitingTsunami = false;
      _tsunamiActive = true;
      _shotActive = true;
    });
    _tsunamiController.forward(from: 0);
    HapticFeedback.heavyImpact();
  }

  void _handleTsunamiStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    setState(() {
      _tsunamiActive = false;
      _shotActive = false;
      _awaitingTsunami = false;
      _shotQuality = null;
      _shotPower = 0;
      _resultApplied = false;
      _fxQuality = null;
    });
  }

  // ---------------------------------------------------------------------------
  // Geometry
  // ---------------------------------------------------------------------------

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  double _clamp01(double value) {
    if (value < 0) return 0;
    if (value > 1) return 1;
    return value;
  }

  double _smoothStep(double edge0, double edge1, double value) {
    final t = _clamp01((value - edge0) / (edge1 - edge0));
    return t * t * (3 - 2 * t);
  }

  double _makeArcHeight(ShotQuality quality, double power) {
    final delta = (power - _shotCenter).abs();
    return (quality == ShotQuality.perfect ? 214.0 : 196.0) -
        delta * 90;
  }

  Offset _makeTarget(double power, double center, double goodHalf) {
    final normalized = (power - center) / goodHalf;
    return Offset(
      _rim.dx + normalized * 15,
      _rim.dy + normalized.abs() * 8,
    );
  }

  Offset _missTarget(double power, double center, double goodHalf) {
    final delta = power - center;
    final severity = _clamp01(
      (delta.abs() - goodHalf) / 0.35,
    );
    if (delta < 0) {
      return Offset(
        _rim.dx - 175 - 280 * severity,
        _rim.dy + 95 + 120 * severity,
      );
    }
    return Offset(
      _rim.dx + 125 + 290 * severity,
      _rim.dy - 15 - 35 * severity,
    );
  }

  Offset _shotPositionFor(double t, ShotQuality quality) {
    final p = _clamp01(t);
    final power = _shotPower;

    if (quality.isMake) {
      final target = _makeTarget(power, _shotCenter, _shotGoodHalf);
      final arc = _makeArcHeight(quality, power);
      if (p <= 0.79) {
        final u = p / 0.79;
        return Offset(
          _lerp(_shotOrigin.dx, target.dx, u),
          _lerp(_shotOrigin.dy, target.dy, u) -
              arc * math.sin(math.pi * u),
        );
      }
      final u = (p - 0.79) / 0.21;
      return Offset(
        target.dx + math.sin(u * math.pi * 2) * 3,
        target.dy + 126 * Curves.easeInCubic.transform(u),
      );
    }

    final target = _missTarget(power, _shotCenter, _shotGoodHalf);
    final arc = 200 + 40 * _clamp01(
      ((power - _shotCenter).abs() - _shotGoodHalf) / 0.35,
    );
    final u = Curves.easeInOutCubic.transform(p);
    var y = _lerp(_shotOrigin.dy, target.dy, u) -
        arc * math.sin(math.pi * u);
    if (p > 0.82) {
      final drop = (p - 0.82) / 0.18;
      y += 280 * drop * drop;
    }
    return Offset(_lerp(_shotOrigin.dx, target.dx, u), y);
  }

  Offset get _ballPosition {
    if (_shotActive && _shotQuality != null && !_tsunamiActive) {
      return _shotPositionFor(_shotController.value, _shotQuality!);
    }
    return _ballHome;
  }

  double get _ballRotation {
    if (_charging) return _chargeController.value * math.pi * 4;
    if (_shotActive) return _shotController.value * math.pi * 9;
    return 0;
  }

  double get _ballOpacity {
    if (_tsunamiActive) return 0;
    // Every pose is holding its own ball, so there is none at rest.
    if (!_shotActive || _shotQuality == null) return 0;
    final t = _shotController.value;
    if (!_shotQuality!.isMake) {
      return 1 - 0.7 * _smoothStep(0.9, 1, t);
    }
    return 1 - _smoothStep(0.93, 1, t);
  }

  double get _ballScale {
    if (!_shotActive || _shotQuality == null) return 1;
    final t = _shotController.value;
    if (!_shotQuality!.isMake) return 1;
    return 1 - 0.16 * _smoothStep(0.79, 1, t);
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.topCenter,
            radius: 1.3,
            colors: [Color(0xFF0E3558), Color(0xFF04101F)],
          ),
        ),
        child: SafeArea(
          minimum: const EdgeInsets.all(8),
          child: Center(
            child: FittedBox(
              fit: BoxFit.contain,
              child: SizedBox(
                width: _designSize.width,
                height: _designSize.height,
                child: AnimatedBuilder(
                  animation: Listenable.merge([
                    _chargeController,
                    _shotController,
                    _fxController,
                    _tsunamiController,
                  ]),
                  builder: (context, _) => _buildGame(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGame() {
    final quality = _shotQuality;
    final showAim = _charging && !_tsunamiActive;
    final charge = _chargeController.value;
    final liveCenter = _charging
        ? _perfectCenterAt(charge)
        : _basePerfectPower;
    final livePerfectHalf = _perfectHalfFor(_difficulty);
    final liveGoodHalf = _goodHalfFor(_difficulty);
    final previewQuality = _qualityForPower(
      _charging ? charge : _basePerfectPower,
      center: liveCenter,
      perfectHalf: livePerfectHalf,
      goodHalf: liveGoodHalf,
    );

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _beginCharge(),
      onPointerUp: (_) => _releaseShot(),
      onPointerCancel: (_) => _cancelCharge(),
      child: MouseRegion(
        cursor: _canShoot
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // The beach artwork.
              Image.asset(
                'assets/court.png',
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
              ),

              // Warm court glow and cinematic edge shading.
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(0.55, 0.48),
                      radius: 0.95,
                      colors: [Color(0x00FFFFFF), Color(0x55030E1B)],
                      stops: [0.55, 1.0],
                    ),
                  ),
                ),
              ),

              // Aim preview while the ball is charging.
              if (showAim)
                IgnorePointer(
                  child: CustomPaint(
                    painter: _TrajectoryPainter(
                      power: charge,
                      quality: previewQuality,
                      ballHome: _shotOrigin,
                      rim: _rim,
                      makeTarget: _makeTarget(
                        charge,
                        liveCenter,
                        liveGoodHalf,
                      ),
                      missTarget: _missTarget(
                        charge,
                        liveCenter,
                        liveGoodHalf,
                      ),
                      arc: previewQuality.isMake
                          ? _makeArcHeight(previewQuality, charge)
                          : 210,
                    ),
                  ),
                ),

              // Charge glow around the ball he is lifting.
              if (_charging && !_tsunamiActive) _buildChargeGlow(),

              // The baller himself.
              if (!_tsunamiActive) _buildBaller(),

              // Ball trail.
              if (_shotActive && quality != null && !_tsunamiActive)
                ..._buildTrail(quality),

              // The basketball.
              if (_ballOpacity > 0.01)
                Positioned(
                  left: _ballPosition.dx - (_ballSize * _ballScale) / 2,
                  top: _ballPosition.dy - (_ballSize * _ballScale) / 2,
                  child: Opacity(
                    opacity: _ballOpacity,
                    child: Transform.rotate(
                      angle: _ballRotation,
                      child: _Basketball(
                        size: _ballSize * _ballScale,
                        charging: _charging,
                        glowColor: _charging
                            ? _qualityColor(previewQuality)
                            : (_fxQuality == null
                                  ? Colors.transparent
                                  : _qualityColor(_fxQuality!)),
                      ),
                    ),
                  ),
                ),

              // Shot particles, net splash and score popup.
              if (_fxQuality != null)
                IgnorePointer(
                  child: _ShotFx(
                    progress: _fxController.value,
                    quality: _fxQuality!,
                    rim: _rim,
                  ),
                ),

              // Tsunami event.
              if (_tsunamiActive) _buildTsunami(),

              // HUD is always above the action, so the score survives a wipeout.
              _buildHud(),

              if (!_tsunamiActive) _buildPowerMeter(),

              // Bottom hint.
              if (!_tsunamiActive) _buildHint(),
            ],
          ),
        ),
      ),
    );
  }

  String get _ballerFrame {
    if (_shotActive && _shotQuality != null) {
      return _shotController.value < 0.55
          ? 'assets/player_shoot4.png'
          : _idleFrame;
    }
    if (_charging) {
      final power = _chargeController.value;
      final index = power < 0.34 ? 0 : (power < 0.68 ? 1 : 2);
      return _chargeFrames[index];
    }
    return _idleFrame;
  }

  Offset get _heldBallSpot {
    final u = _chargeController.value * (_chargeBallSpots.length - 1);
    final i = u.floor().clamp(0, _chargeBallSpots.length - 2);
    return Offset.lerp(_chargeBallSpots[i], _chargeBallSpots[i + 1], u - i)!;
  }

  Widget _buildBaller() {
    const double width = _charWidth * _charScale;
    const double height = _charHeight * _charScale;

    return Positioned(
      left: _charLeft,
      top: _charTop,
      width: width,
      height: height,
      child: IgnorePointer(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // Contact shadow under his feet.
            Positioned(
              left: width * 0.28,
              right: width * 0.28,
              bottom: 52,
              child: Container(
                height: 13,
                decoration: const BoxDecoration(
                  color: Color(0x3D2A1B08),
                  borderRadius: BorderRadius.all(Radius.elliptical(120, 13)),
                  boxShadow: [
                    BoxShadow(color: Color(0x590F0A03), blurRadius: 10),
                  ],
                ),
              ),
            ),
            Positioned.fill(
              child: Image.asset(
                _ballerFrame,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.none,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChargeGlow() {
    final spot = _heldBallSpot;
    final charge = _chargeController.value;
    final color = _qualityColor(
      _qualityForPower(
        charge,
        center: _perfectCenterAt(charge),
        perfectHalf: _perfectHalfFor(_difficulty),
        goodHalf: _goodHalfFor(_difficulty),
      ),
    );
    final pulse = 0.32 + 0.20 * math.sin(charge * math.pi * 3);
    return Positioned(
      left: spot.dx - 47,
      top: spot.dy - 47,
      width: 94,
      height: 94,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                color.withValues(alpha: pulse),
                color.withValues(alpha: 0),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildTrail(ShotQuality quality) {
    final trailColor = _qualityColor(quality);
    return List<Widget>.generate(6, (index) {
      final t = _shotController.value - (index + 1) * 0.024;
      if (t < 0 || t > 1) return const SizedBox.shrink();
      final position = _shotPositionFor(t, quality);
      final size = _ballSize * (0.72 - index * 0.08);
      return Positioned(
        left: position.dx - size / 2,
        top: position.dy - size / 2,
        child: IgnorePointer(
          child: Opacity(
            opacity: _clamp(0.30 - index * 0.04, 0.0, 0.30),
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: trailColor,
                boxShadow: [
                  BoxShadow(
                    color: trailColor.withValues(alpha: 0.5),
                    blurRadius: 18,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildHud() {
    return Positioned(
      top: 20,
      left: 24,
      right: 24,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _LogoPanel(),
          const Spacer(),
          _Scoreboard(
            score: _score,
            best: _bestScore,
            newBest: _newBest,
            perfects: _perfects,
            goods: _goods,
            misses: _misses,
            streak: _streak,
          ),
        ],
      ),
    );
  }

  Widget _buildPowerMeter() {
    final charging = _charging;
    final charge = _chargeController.value;
    final value = charging
        ? charge
        : (_shotActive ? _shotPower : 0.0);
    final center = charging
        ? _perfectCenterAt(charge)
        : (_shotActive ? _shotCenter : _basePerfectPower);
    final perfectHalf = _shotActive
        ? _shotPerfectHalf
        : _perfectHalfFor(_difficulty);
    final goodHalf = _shotActive
        ? _shotGoodHalf
        : _goodHalfFor(_difficulty);
    final quality = charging
        ? _qualityForPower(
            charge,
            center: center,
            perfectHalf: perfectHalf,
            goodHalf: goodHalf,
          )
        : (_shotActive ? _shotQuality : null);
    final label = charging
        ? _powerLabel(quality)
        : (_shotActive ? 'SHOT AWAY!' : 'HOLD ANYWHERE TO CHARGE');

    return Positioned(
      left: 0,
      right: 0,
      bottom: 58,
      child: IgnorePointer(
        child: Center(
          child: SizedBox(
            width: 650,
            child: _PowerMeter(
              value: value,
              active: charging || _shotActive,
              quality: quality,
              label: label,
              center: center,
              perfectHalf: perfectHalf,
              goodHalf: goodHalf,
            ),
          ),
        ),
      ),
    );
  }

  String _powerLabel(ShotQuality? quality) {
    switch (quality) {
      case ShotQuality.perfect:
        return 'PERFECT WINDOW — LET IT FLY!';
      case ShotQuality.good:
        return 'GOOD WINDOW — KEEP IT STEADY';
      case ShotQuality.missShort:
        return 'TOO WEAK — CHARGE A LITTLE MORE';
      case ShotQuality.missLong:
        return 'TOO STRONG — EASE OFF';
      case null:
        return 'HOLD TO CHARGE';
    }
  }

  Widget _buildHint() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 16,
      child: IgnorePointer(
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _HintChip(
                color: const Color(0xFFFFD54F),
                text: 'PERFECT = 2 PTS',
              ),
              const SizedBox(width: 10),
              _HintChip(
                color: const Color(0xFF7EE7FF),
                text: 'GOOD = 1 PT',
              ),
              const SizedBox(width: 10),
              _HintChip(
                color: const Color(0xFFFF8A65),
                text: 'MISS = TSUNAMI',
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tsunami
  // ---------------------------------------------------------------------------

  Widget _buildTsunami() {
    final t = _tsunamiController.value;
    final fadeOut = 1 - _smoothStep(0.90, 1, t);
    final warningIn = _smoothStep(0.03, 0.12, t);
    final warningOut = 1 - _smoothStep(0.30, 0.44, t);
    final warningOpacity = _clamp01(warningIn * warningOut);

    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Opacity(
              opacity: fadeOut,
              child: CustomPaint(
                painter: _TsunamiPainter(progress: t),
              ),
            ),

            // The beach baller gets carried away by the wave.
            if (t > 0.10) _buildSweptPlayer(t),

            // The famous last words.
            if (t > 0.16 && t < 0.90) _buildShout(t),

            // Warning title.
            if (warningOpacity > 0.01)
              Positioned(
                top: 130,
                left: 0,
                right: 0,
                child: Opacity(
                  opacity: warningOpacity,
                  child: Transform.scale(
                    scale: 0.85 +
                        0.15 *
                            Curves.elasticOut.transform(
                              _clamp01(t / 0.22),
                            ),
                    child: const Center(
                      child: _OutlinedText(
                        text: 'TSUNAMI!',
                        fontSize: 76,
                        fill: Color(0xFFFF6E40),
                        strokeWidth: 10,
                        letterSpacing: 4,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSweptPlayer(double t) {
    final active = _clamp01((t - 0.10) / 0.62);
    final drag = Curves.easeInCubic.transform(active);
    final fade = 1 - _smoothStep(0.78, 0.96, active);
    final centerX = _lerp(_charAnchorX, -190, drag) +
        math.sin(active * math.pi * 5.2) * 26;
    final centerY = _lerp(_art(510, 662).dy, 190, drag) +
        math.sin(active * math.pi * 4.4) * 24;
    final angle = _lerp(-0.10, -1.05, drag) +
        math.sin(active * math.pi * 6.5) * 0.20;
    final scale = _lerp(1.0, 0.82, drag);
    const spriteWidth = 210.0 * _charScale;
    const spriteHeight = 320.0 * _charScale;

    return Positioned(
      left: centerX - (spriteWidth * scale) / 2,
      top: centerY - (spriteHeight * scale) / 2,
      child: Opacity(
        opacity: _clamp01(fade),
        child: Transform.rotate(
          angle: angle,
          child: SizedBox(
            width: spriteWidth * scale,
            height: spriteHeight * scale,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                // Foam splash at the waterline.
                Positioned(
                  left: -36 * scale,
                  right: -36 * scale,
                  bottom: spriteHeight * scale * 0.16,
                  height: 130 * scale,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.all(
                        Radius.elliptical(160 * scale, 65 * scale),
                      ),
                      gradient: RadialGradient(
                        colors: [
                          Colors.white.withValues(alpha: 0.82),
                          const Color(0xFFB9F4FF).withValues(alpha: 0.42),
                          const Color(0xFF2AB9E8).withValues(alpha: 0.05),
                          Colors.transparent,
                        ],
                        stops: const [0.0, 0.35, 0.68, 1.0],
                      ),
                    ),
                  ),
                ),
                // Lower body disappears into the surge.
                ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white,
                      Colors.white,
                      Colors.transparent,
                    ],
                    stops: [0.0, 0.52, 0.84],
                  ).createShader(rect),
                  child: Image.asset(
                    'assets/player_shoot2.png',
                    width: spriteWidth * scale,
                    height: spriteHeight * scale,
                    filterQuality: FilterQuality.none,
                  ),
                ),
                // A little white chop in front of the waist.
                Positioned(
                  left: -4 * scale,
                  right: 8 * scale,
                  bottom: spriteHeight * scale * 0.36,
                  child: Container(
                    height: 3.5 * scale,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      gradient: LinearGradient(
                        colors: [
                          Colors.white.withValues(alpha: 0.0),
                          Colors.white.withValues(alpha: 0.7),
                          Colors.white.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildShout(double t) {
    final pop = Curves.elasticOut.transform(_clamp01((t - 0.16) / 0.20));
    final fade = 1 - _smoothStep(0.78, 0.92, t);
    final shakeX = math.sin(t * 70) * 4;
    final shakeY = math.cos(t * 61) * 3;

    return Positioned(
      top: 235,
      left: 82,
      child: Opacity(
        opacity: _clamp01(fade),
        child: Transform.translate(
          offset: Offset(shakeX, shakeY),
          child: Transform.rotate(
            angle: -0.055 + math.sin(t * 26) * 0.012,
            child: Transform.scale(
              scale: 0.45 + 0.55 * pop,
              alignment: Alignment.bottomLeft,
              child: const _SpeechBubble(
                text: 'MAAAAAAMAAAAAA!',
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Colors used by several widgets.
  // ---------------------------------------------------------------------------

  Color _qualityColor(ShotQuality quality) {
    switch (quality) {
      case ShotQuality.perfect:
        return const Color(0xFFFFD54F);
      case ShotQuality.good:
        return const Color(0xFF7EE7FF);
      case ShotQuality.missShort:
      case ShotQuality.missLong:
        return const Color(0xFFFF7A59);
    }
  }
}

// -----------------------------------------------------------------------------
// HUD
// -----------------------------------------------------------------------------

class _LogoPanel extends StatelessWidget {
  const _LogoPanel();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 22, 10),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xE6132C4A), Color(0xD909192C)],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0x6648D7FF), width: 1.5),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 22,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [Color(0xFFFFC465), Color(0xFFFF7A18)],
              ),
              boxShadow: [
                BoxShadow(color: Color(0xAAFF8A00), blurRadius: 16),
              ],
            ),
            child: const Icon(
              Icons.sports_basketball,
              color: Color(0xFF5A2505),
              size: 36,
            ),
          ),
          const SizedBox(width: 13),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ShaderMask(
                shaderCallback: (rect) => const LinearGradient(
                  colors: [Color(0xFFFFF1A8), Color(0xFFFFB52E)],
                ).createShader(rect),
                child: const Text(
                  'RENO SHOT',
                  style: TextStyle(
                    fontSize: 29,
                    height: 0.95,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 2.4,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'BEACH BALLIN\'',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 3.4,
                  color: const Color(0xFF8DE8FF).withValues(alpha: 0.85),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Scoreboard extends StatelessWidget {
  const _Scoreboard({
    required this.score,
    required this.best,
    required this.newBest,
    required this.perfects,
    required this.goods,
    required this.misses,
    required this.streak,
  });

  final int score;
  final int best;
  final bool newBest;
  final int perfects;
  final int goods;
  final int misses;
  final int streak;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xEA122E4C), Color(0xE3091A2D)],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0x6648D7FF), width: 1.5),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 22,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StatTile(
            label: 'TOTAL SCORE',
            value: '$score',
            accent: const Color(0xFFFFD54F),
            icon: Icons.stars_rounded,
            wide: true,
            valueKey: ValueKey<int>(score),
          ),
          _StatDivider(color: const Color(0xFFFFD54F)),
          _StatTile(
            label: 'BEST',
            value: '$best',
            accent: const Color(0xFF7CFFCB),
            icon: Icons.emoji_events_rounded,
            sublabel: newBest ? 'NEW BEST!' : null,
            valueKey: ValueKey<String>('best-$best'),
          ),
          _StatDivider(color: const Color(0xFF7CFFCB)),
          _StatTile(
            label: 'PERFECT',
            value: '$perfects',
            accent: const Color(0xFFFFD54F),
            sublabel: '2 PTS',
          ),
          _StatDivider(color: const Color(0xFFFFD54F)),
          _StatTile(
            label: 'GOOD',
            value: '$goods',
            accent: const Color(0xFF7EE7FF),
            sublabel: '1 PT',
          ),
          _StatDivider(color: const Color(0xFF7EE7FF)),
          _StatTile(
            label: 'MISSED',
            value: '$misses',
            accent: const Color(0xFFFF8A65),
            sublabel: 'TSUNAMI',
          ),
          _StatDivider(color: const Color(0xFFFF8A65)),
          _StatTile(
            label: 'STREAK',
            value: streak > 0 ? 'x$streak' : '—',
            accent: streak > 0
                ? const Color(0xFFFFA726)
                : const Color(0xFF7F95A8),
            icon: Icons.local_fire_department_rounded,
            valueKey: ValueKey<int>(streak),
          ),
        ],
      ),
    );
  }
}

class _StatDivider extends StatelessWidget {
  const _StatDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 46,
      margin: const EdgeInsets.symmetric(horizontal: 11),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0.0),
            color.withValues(alpha: 0.45),
            color.withValues(alpha: 0.0),
          ],
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.accent,
    this.icon,
    this.sublabel,
    this.wide = false,
    this.valueKey,
  });

  final String label;
  final String value;
  final Color accent;
  final IconData? icon;
  final String? sublabel;
  final bool wide;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: wide ? 152 : 104,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13, color: accent),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  style: TextStyle(
                    fontSize: 10,
                    height: 1,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.35,
                    color: accent.withValues(alpha: 0.9),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                switchInCurve: Curves.easeOutBack,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, animation) => ScaleTransition(
                  scale: Tween<double>(begin: 1.45, end: 1.0).animate(
                    animation,
                  ),
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: Text(
                  value,
                  key: valueKey ?? ValueKey<String>(value),
                  style: TextStyle(
                    fontSize: wide ? 34 : 28,
                    height: 0.95,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    shadows: [
                      Shadow(
                        color: accent.withValues(alpha: 0.8),
                        blurRadius: 12,
                      ),
                      const Shadow(
                        color: Color(0xAA000000),
                        offset: Offset(0, 2),
                        blurRadius: 2,
                      ),
                    ],
                  ),
                ),
              ),
              if (sublabel != null) ...[
                const SizedBox(width: 5),
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(
                    sublabel!,
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.9,
                      color: accent.withValues(alpha: 0.65),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _HintChip extends StatelessWidget {
  const _HintChip({required this.color, required this.text});

  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xB3061626),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color.withValues(alpha: 0.95),
          fontSize: 11,
          fontWeight: FontWeight.w900,
          letterSpacing: 1.4,
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Power meter
// -----------------------------------------------------------------------------

class _PowerMeter extends StatelessWidget {
  const _PowerMeter({
    required this.value,
    required this.active,
    required this.quality,
    required this.label,
    required this.center,
    required this.perfectHalf,
    required this.goodHalf,
  });

  final double value;
  final bool active;
  final ShotQuality? quality;
  final String label;
  final double center;
  final double perfectHalf;
  final double goodHalf;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 10),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xE60B2138), Color(0xE6071627)],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active
              ? const Color(0xAA48D7FF)
              : const Color(0x443D9FC4),
          width: 1.4,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x77000000),
            blurRadius: 18,
            offset: Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active
                      ? const Color(0xFFFFD54F)
                      : const Color(0xFF648499),
                  boxShadow: active
                      ? const [
                          BoxShadow(
                            color: Color(0xCCFFD54F),
                            blurRadius: 10,
                          ),
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5,
                  color: active
                      ? Colors.white
                      : const Color(0xFF8FB0C4),
                ),
              ),
              const Spacer(),
              Text(
                '${(value * 100).round()}%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: active
                      ? (quality == null
                            ? Colors.white
                            : _meterColor(quality!))
                      : const Color(0xFF8FB0C4),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 22,
            width: double.infinity,
            child: CustomPaint(
              painter: _PowerMeterPainter(
                value: value,
                active: active,
                center: center,
                perfectHalf: perfectHalf,
                goodHalf: goodHalf,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static Color _meterColor(ShotQuality quality) {
    switch (quality) {
      case ShotQuality.perfect:
        return const Color(0xFF76FF8A);
      case ShotQuality.good:
        return const Color(0xFFFFD54F);
      case ShotQuality.missShort:
      case ShotQuality.missLong:
        return const Color(0xFFFF7A59);
    }
  }
}

class _PowerMeterPainter extends CustomPainter {
  const _PowerMeterPainter({
    required this.value,
    required this.active,
    required this.center,
    required this.perfectHalf,
    required this.goodHalf,
  });

  final double value;
  final bool active;
  final double center;
  final double perfectHalf;
  final double goodHalf;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, radius);

    canvas.save();
    canvas.clipRRect(rrect);

    // Dark track.
    canvas.drawRect(rect, Paint()..color = const Color(0xFF04111D));

    // Good zones.
    final goodPaint = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xFFFFA726), Color(0xFFFFD54F)],
      ).createShader(rect);
    _drawZone(
      canvas,
      rect,
      _clamp01(center - goodHalf),
      _clamp01(center + goodHalf),
      goodPaint,
    );

    // Perfect zone.
    final perfectRect = _zoneRect(
      rect,
      center - perfectHalf,
      center + perfectHalf,
    );
    canvas.drawRect(
      perfectRect,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF39E36B), Color(0xFFA8FF6A)],
        ).createShader(perfectRect),
    );

    // Glossy highlight.
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height * 0.42),
      Paint()..color = Colors.white.withValues(alpha: 0.09),
    );

    // Tick at the perfect center.
    final perfectX = _clamp01(center) * size.width;
    canvas.drawLine(
      Offset(perfectX, 1),
      Offset(perfectX, size.height - 1),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.8)
        ..strokeWidth = 1.5,
    );
    canvas.restore();

    // Border.
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = const Color(0x7748D7FF),
    );

    // Marker.
    final markerX = _clamp01(value) * size.width;
    final color = active
        ? (_meterColorFor(value))
        : const Color(0xFF8FB0C4);

    canvas.drawCircle(
      Offset(markerX, size.height / 2),
      8,
      Paint()
        ..color = color.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    canvas.drawCircle(
      Offset(markerX, size.height / 2),
      4.6,
      Paint()..color = Colors.white,
    );
    canvas.drawCircle(
      Offset(markerX, size.height / 2),
      3,
      Paint()..color = color,
    );
  }

  Rect _zoneRect(Rect rect, double from, double to) {
    final left = rect.left + rect.width * _clamp01(from);
    final right = rect.left + rect.width * _clamp01(to);
    return Rect.fromLTRB(left, rect.top, right, rect.bottom);
  }

  void _drawZone(
    Canvas canvas,
    Rect rect,
    double from,
    double to,
    Paint paint,
  ) {
    canvas.drawRect(_zoneRect(rect, from, to), paint);
  }

  Color _meterColorFor(double value) {
    final delta = (value - center).abs();
    if (delta <= perfectHalf) return const Color(0xFF76FF8A);
    if (delta <= goodHalf) return const Color(0xFFFFD54F);
    return const Color(0xFFFF7A59);
  }

  @override
  bool shouldRepaint(covariant _PowerMeterPainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.active != active ||
        oldDelegate.center != center ||
        oldDelegate.perfectHalf != perfectHalf ||
        oldDelegate.goodHalf != goodHalf;
  }
}

// -----------------------------------------------------------------------------
// Aim trajectory
// -----------------------------------------------------------------------------

class _TrajectoryPainter extends CustomPainter {
  const _TrajectoryPainter({
    required this.power,
    required this.quality,
    required this.ballHome,
    required this.rim,
    required this.makeTarget,
    required this.missTarget,
    required this.arc,
  });

  final double power;
  final ShotQuality quality;
  final Offset ballHome;
  final Offset rim;
  final Offset makeTarget;
  final Offset missTarget;
  final double arc;

  @override
  void paint(Canvas canvas, Size size) {
    final color = _colorFor(quality);
    final target = quality.isMake ? makeTarget : missTarget;
    final end = quality.isMake ? 0.79 : 0.86;

    // Dotted flight path.
    for (var i = 1; i <= 22; i++) {
      final t = end * i / 22;
      final u = t / end;
      final position = Offset(
        _lerp(ballHome.dx, target.dx, u),
        _lerp(ballHome.dy, target.dy, u) -
            arc * math.sin(math.pi * u),
      );
      final radius = 5.5 - (i / 22) * 2.0;
      canvas.drawCircle(
        position,
        radius,
        Paint()
          ..color = color.withValues(alpha: 0.60 - (i / 22) * 0.35),
      );
      if (i % 4 == 0) {
        canvas.drawCircle(
          position,
          radius + 5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4
            ..color = color.withValues(alpha: 0.22),
        );
      }
    }

    // Target ring / reticle.
    final targetColor = quality.isMake
        ? color
        : const Color(0xFFFF7A59);
    final pulse = 1 + 0.08 * math.sin(power * math.pi * 8);
    canvas.drawCircle(
      rim,
      42 * pulse,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = targetColor.withValues(alpha: 0.55),
    );
    canvas.drawCircle(
      rim,
      7 * pulse,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = targetColor.withValues(alpha: 0.9),
    );
    for (var i = 0; i < 4; i++) {
      final angle = i * math.pi / 2 + power * 2.4;
      final inner = Offset(
        rim.dx + math.cos(angle) * 28,
        rim.dy + math.sin(angle) * 28,
      );
      final outer = Offset(
        rim.dx + math.cos(angle) * 43,
        rim.dy + math.sin(angle) * 43,
      );
      canvas.drawLine(
        inner,
        outer,
        Paint()
          ..color = targetColor.withValues(alpha: 0.72)
          ..strokeWidth = 2.2,
      );
    }
  }

  static Color _colorFor(ShotQuality quality) {
    switch (quality) {
      case ShotQuality.perfect:
        return const Color(0xFF76FF8A);
      case ShotQuality.good:
        return const Color(0xFFFFD54F);
      case ShotQuality.missShort:
      case ShotQuality.missLong:
        return const Color(0xFFFF7A59);
    }
  }

  @override
  bool shouldRepaint(covariant _TrajectoryPainter oldDelegate) {
    return oldDelegate.power != power || oldDelegate.quality != quality;
  }
}

// -----------------------------------------------------------------------------
// Basketball
// -----------------------------------------------------------------------------

class _Basketball extends StatelessWidget {
  const _Basketball({
    required this.size,
    required this.charging,
    required this.glowColor,
  });

  final double size;
  final bool charging;
  final Color glowColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.38),
            blurRadius: 16,
            offset: const Offset(5, 10),
          ),
          if (charging || glowColor != Colors.transparent)
            BoxShadow(
              color: glowColor.withValues(alpha: 0.58),
              blurRadius: charging ? 28 : 20,
              spreadRadius: charging ? 4 : 1,
            ),
        ],
      ),
      child: Image.asset(
        'assets/ball.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.none,
      ),
    );
  }
}

double _lerp(double a, double b, double t) => a + (b - a) * t;

double _clamp(double value, double lower, double upper) {
  if (value < lower) return lower;
  if (value > upper) return upper;
  return value;
}

double _clamp01(double value) => _clamp(value, 0, 1);

// -----------------------------------------------------------------------------
// Shot effects
// -----------------------------------------------------------------------------

class _ShotFx extends StatelessWidget {
  const _ShotFx({
    required this.progress,
    required this.quality,
    required this.rim,
  });

  final double progress;
  final ShotQuality quality;
  final Offset rim;

  @override
  Widget build(BuildContext context) {
    final perfect = quality == ShotQuality.perfect;
    final color = perfect
        ? const Color(0xFFFFD54F)
        : quality == ShotQuality.good
        ? const Color(0xFF7EE7FF)
        : const Color(0xFFFF7A59);

    final popIn = Curves.elasticOut.transform(_clamp01(progress / 0.24));
    final fade = progress < 0.70
        ? 1.0
        : _clamp01(1 - (progress - 0.70) / 0.30);
    final title = perfect
        ? 'PERFECT SHOT!'
        : quality == ShotQuality.good
        ? 'GOOD SHOT!'
        : 'MISSED!';

    return Stack(
      fit: StackFit.expand,
      children: [
        // Perfect shots get a quick golden screen kiss.
        if (perfect)
          Opacity(
            opacity: (1 - _clamp01(progress / 0.25)) * 0.22,
            child: const ColoredBox(color: Color(0xFFFFD54F)),
          ),

        CustomPaint(
          painter: _ShotFxPainter(
            progress: progress,
            quality: quality,
            rim: rim,
          ),
        ),

        // Floating score text in the middle of the screen.
        Positioned(
          top: perfect ? 300 : 330,
          left: 0,
          right: 0,
          child: Opacity(
            opacity: fade,
            child: Transform.scale(
              scale: 0.5 + 0.5 * popIn,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _OutlinedText(
                    text: title,
                    fontSize: perfect ? 78 : 62,
                    fill: color,
                    strokeWidth: perfect ? 10 : 8,
                    letterSpacing: 2,
                    glow: color,
                  ),
                  if (quality.isMake) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: color.withValues(alpha: 0.7),
                          width: 1.4,
                        ),
                      ),
                      child: Text(
                        quality == ShotQuality.perfect
                            ? '+2 POINTS'
                            : '+1 POINT',
                        style: TextStyle(
                          color: color,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 2.2,
                        ),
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
  }
}

class _ShotFxPainter extends CustomPainter {
  const _ShotFxPainter({
    required this.progress,
    required this.quality,
    required this.rim,
  });

  final double progress;
  final ShotQuality quality;
  final Offset rim;

  @override
  void paint(Canvas canvas, Size size) {
    final t = _clamp01(progress);
    final perfect = quality == ShotQuality.perfect;
    final color = perfect
        ? const Color(0xFFFFD54F)
        : quality == ShotQuality.good
        ? const Color(0xFF7EE7FF)
        : const Color(0xFFFF7A59);

    if (quality.isMake) {
      // Net ripple rings.
      for (var i = 0; i < 3; i++) {
        final local = _clamp01((t - i * 0.08) / 0.48);
        if (local <= 0 || local >= 1) continue;
        final radius = 18 + local * (perfect ? 105 : 72);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(rim.dx, rim.dy + 48 + local * 80),
            width: radius * 1.2,
            height: radius * 0.42,
          ),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3 - local * 2
            ..color = color.withValues(alpha: (1 - local) * 0.72),
        );
      }

      // Spark burst.
      final count = perfect ? 34 : 17;
      for (var i = 0; i < count; i++) {
        final angle = (i / count) * math.pi * 2 +
            math.sin(i * 2.3) * 0.35;
        final speed = perfect ? 150.0 : 95.0;
        final distance = (perfect ? 90 : 55) +
            speed * Curves.easeOutCubic.transform(t) *
                (0.55 + 0.45 * math.sin(i * 1.7).abs());
        final gravity = 190 * t * t;
        final position = Offset(
          rim.dx + math.cos(angle) * distance,
          rim.dy + math.sin(angle) * distance * 0.72 +
              45 + gravity,
        );
        final opacity = _clamp01(1 - t);
        final radius = (perfect ? 5.5 : 4.0) *
            (1 - t * 0.5) *
            (0.7 + 0.6 * math.sin(i * 3.1).abs());
        canvas.drawCircle(
          position,
          radius,
          Paint()..color = color.withValues(alpha: opacity),
        );
        if (i % (perfect ? 5 : 6) == 0) {
          _drawStar(
            canvas,
            position,
            radius * 2.2,
            Paint()..color = Colors.white.withValues(alpha: opacity * 0.9),
          );
        }
      }

      // Central flash.
      if (t < 0.32) {
        final local = t / 0.32;
        canvas.drawCircle(
          rim,
          22 + local * (perfect ? 90 : 60),
          Paint()
            ..color = Colors.white.withValues(
              alpha: (1 - local) * (perfect ? 0.55 : 0.3),
            )
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
        );
      }
    } else {
      // A little dust puff where the miss lands.
      final local = _clamp01((t - 0.48) / 0.5);
      if (local > 0) {
        for (var i = 0; i < 10; i++) {
          final angle = math.pi + (i / 9) * math.pi;
          final distance = 20 + local * 70 * (0.5 + (i % 3) * 0.22);
          canvas.drawCircle(
            Offset(
              rim.dx + math.cos(angle) * distance,
              rim.dy + 180 + math.sin(angle) * distance * 0.35,
            ),
            3.5 * (1 - local),
            Paint()
              ..color = const Color(0xFFB9D8EA).withValues(
                alpha: (1 - local) * 0.35,
              ),
          );
        }
      }
    }
  }

  static double _clamp01(double value) {
    if (value < 0) return 0;
    if (value > 1) return 1;
    return value;
  }

  void _drawStar(
    Canvas canvas,
    Offset center,
    double radius,
    Paint paint,
  ) {
    final path = Path();
    for (var i = 0; i < 8; i++) {
      final angle = -math.pi / 2 + i * math.pi / 4;
      final r = i.isEven ? radius : radius * 0.34;
      final point = Offset(
        center.dx + math.cos(angle) * r,
        center.dy + math.sin(angle) * r,
      );
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    path.close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ShotFxPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.quality != quality;
  }
}

class _OutlinedText extends StatelessWidget {
  const _OutlinedText({
    required this.text,
    required this.fontSize,
    required this.fill,
    required this.strokeWidth,
    this.letterSpacing = 0,
    this.glow,
  });

  final String text;
  final double fontSize;
  final Color fill;
  final double strokeWidth;
  final double letterSpacing;
  final Color? glow;

  @override
  Widget build(BuildContext context) {
    final baseStyle = TextStyle(
      fontSize: fontSize,
      height: 1,
      fontWeight: FontWeight.w900,
      letterSpacing: letterSpacing,
    );

    return Stack(
      alignment: Alignment.center,
      children: [
        if (glow != null)
          Text(
            text,
            textAlign: TextAlign.center,
            style: baseStyle.copyWith(
              color: glow!.withValues(alpha: 0.55),
              shadows: [
                Shadow(color: glow!, blurRadius: 28),
                Shadow(color: glow!, blurRadius: 52),
              ],
            ),
          ),
        Text(
          text,
          textAlign: TextAlign.center,
          style: baseStyle.copyWith(
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = strokeWidth
              ..strokeJoin = StrokeJoin.round
              ..color = const Color(0xFF071522),
          ),
        ),
        Text(
          text,
          textAlign: TextAlign.center,
          style: baseStyle.copyWith(
            color: fill,
            shadows: const [
              Shadow(
                color: Color(0xAA000000),
                offset: Offset(0, 3),
                blurRadius: 5,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Tsunami visuals
// -----------------------------------------------------------------------------

class _TsunamiPainter extends CustomPainter {
  const _TsunamiPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final t = _clamp01(progress);
    final rise = Curves.easeInCubic.transform(
      _clamp01((t - 0.02) / 0.32),
    );
    final sweep = Curves.easeOutCubic.transform(
      _clamp01((t - 0.03) / 0.58),
    );
    final recess = Curves.easeInCubic.transform(
      _clamp01((t - 0.84) / 0.16),
    );
    final fade = 1 - recess;

    if (fade <= 0) return;

    // Stormy sky tint.
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF031B32).withValues(
        alpha: 0.26 * rise * fade,
      ),
    );

    final level = size.height * (1.18 - 0.82 * rise + 0.30 * recess);
    final crestX = size.width * (1.15 - 1.38 * sweep);
    final topAmplitude = 22 + 34 * rise;

    _drawWaterLayer(
      canvas,
      size,
      level: level + 56,
      amplitude: topAmplitude * 0.55,
      phase: 2.0 + t * 9,
      crestX: crestX + 80,
      topColors: [
        const Color(0xCC0B4E80),
        const Color(0xFF062A49),
      ],
      foamAlpha: 0.25,
      fade: fade,
    );
    _drawWaterLayer(
      canvas,
      size,
      level: level + 25,
      amplitude: topAmplitude * 0.78,
      phase: 0.8 + t * 12,
      crestX: crestX + 30,
      topColors: [
        const Color(0xDD1476AE),
        const Color(0xFF07365C),
      ],
      foamAlpha: 0.48,
      fade: fade,
    );
    _drawWaterLayer(
      canvas,
      size,
      level: level,
      amplitude: topAmplitude,
      phase: t * 15,
      crestX: crestX,
      topColors: [
        const Color(0xF22AB9E8),
        const Color(0xEE0B5A91),
        const Color(0xFF073C66),
      ],
      foamAlpha: 0.95,
      fade: fade,
    );

    // Fast white streaks in the water.
    final streakPaint = Paint()
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 34; i++) {
      final x = size.width *
              ((i * 0.087 + 1.3 - t * 1.15) % 1.3) -
          0.15 * size.width;
      final y = level + 34 + (i * 43) % (size.height - level + 20);
      final length = 42 + (i % 5) * 18;
      streakPaint.color = Colors.white.withValues(
        alpha: 0.06 + (i % 4) * 0.022,
      );
      canvas.drawLine(
        Offset(x, y),
        Offset(x + length, y + math.sin(i + t * 8) * 3),
        streakPaint,
      );
    }

    // Spray droplets blown off the crest.
    for (var i = 0; i < 22; i++) {
      final local = _clamp01((t - 0.04) / 0.55);
      final dx = crestX -
          60 +
          math.sin(i * 3.7) * (70 + 120 * local);
      final dy = level -
          20 -
          (i % 5) * 17 -
          local * 180 * (0.3 + (i % 4) * 0.15);
      canvas.drawCircle(
        Offset(dx, dy),
        2.2 + (i % 3),
        Paint()..color = Colors.white.withValues(
          alpha: 0.32 * (1 - local) * fade,
        ),
      );
    }

    // A bright surge line right at the leading edge.
    final path = _surfacePath(
      size,
      level,
      topAmplitude * 1.06,
      t * 15,
      crestX,
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..color = Colors.white.withValues(alpha: 0.34 * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..color = Colors.white.withValues(alpha: 0.85 * fade),
    );
  }

  void _drawWaterLayer(
    Canvas canvas,
    Size size, {
    required double level,
    required double amplitude,
    required double phase,
    required double crestX,
    required List<Color> topColors,
    required double foamAlpha,
    required double fade,
  }) {
    final path = _surfacePath(size, level, amplitude, phase, crestX)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    final rect = Rect.fromLTRB(0, level - 90, size.width, size.height);
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            for (final color in topColors)
              color.withValues(alpha: color.a * fade),
          ],
        ).createShader(rect),
    );

    // Foam dots along the surface.
    for (var i = 0; i < 56; i++) {
      final x = (i / 56) * size.width;
      final y = _surfaceY(x, size, level, amplitude, phase, crestX);
      final radius = 2.0 + (math.sin(i * 4.1) + 1) * 3.2;
      canvas.drawCircle(
        Offset(x + math.sin(i * 7.3) * 6, y - 2),
        radius,
        Paint()..color = Colors.white.withValues(
          alpha: (0.10 + 0.22 * (i % 3)) * foamAlpha * fade,
        ),
      );
    }

    canvas.drawPath(
      _surfacePath(size, level, amplitude, phase, crestX),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..color = Colors.white.withValues(
          alpha: 0.25 * foamAlpha * fade,
        )
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
  }

  Path _surfacePath(
    Size size,
    double level,
    double amplitude,
    double phase,
    double crestX,
  ) {
    final path = Path();
    for (var x = 0.0; x <= size.width; x += 10) {
      final y = _surfaceY(x, size, level, amplitude, phase, crestX);
      if (x == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    return path;
  }

  double _surfaceY(
    double x,
    Size size,
    double level,
    double amplitude,
    double phase,
    double crestX,
  ) {
    final wave = math.sin(x * 0.011 + phase) * amplitude +
        math.sin(x * 0.0253 - phase * 1.7) * amplitude * 0.32;
    final crestDelta = (x - crestX) / 300;
    final crest = -170 *
        math.exp(-crestDelta * crestDelta) *
        (0.55 + 0.45 * math.sin(progress * math.pi));
    return level + wave + crest;
  }

  @override
  bool shouldRepaint(covariant _TsunamiPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

class _SpeechBubble extends StatelessWidget {
  const _SpeechBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: const _SpeechBubblePainter(),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(34, 24, 34, 52),
        child: _OutlinedText(
          text: text,
          fontSize: 56,
          fill: const Color(0xFFFFF3A6),
          strokeWidth: 8,
          letterSpacing: 2.4,
          glow: const Color(0xFFFF8A00),
        ),
      ),
    );
  }
}

class _SpeechBubblePainter extends CustomPainter {
  const _SpeechBubblePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final bubble = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, size.width, size.height - 34),
      const Radius.circular(26),
    );

    canvas.drawRRect(
      bubble.shift(const Offset(6, 8)),
      Paint()..color = Colors.black.withValues(alpha: 0.34),
    );

    final path = Path()..addRRect(bubble);
    path
      ..moveTo(52, size.height - 38)
      ..lineTo(26, size.height - 2)
      ..lineTo(116, size.height - 36)
      ..close();

    canvas.drawPath(
      path,
      Paint()..color = const Color(0xFFFFF8DA),
    );

    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeJoin = StrokeJoin.round
        ..color = const Color(0xFF071522),
    );

    // Comic burst lines.
    final linePaint = Paint()
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFFFF8A00);
    canvas.drawLine(
      const Offset(18, 18),
      const Offset(2, 4),
      linePaint,
    );
    canvas.drawLine(
      Offset(size.width - 18, 18),
      Offset(size.width - 2, 4),
      linePaint,
    );
    canvas.drawLine(
      Offset(size.width - 20, size.height - 58),
      Offset(size.width + 4, size.height - 46),
      linePaint,
    );
  }

  @override
  bool shouldRepaint(covariant _SpeechBubblePainter oldDelegate) => false;
}
