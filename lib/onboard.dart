import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:camera/camera.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'widgets.dart';
import 'api_service.dart';

class OnboardingFlow extends StatefulWidget {
  const OnboardingFlow({super.key});
  @override
  State<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends State<OnboardingFlow>
    with TickerProviderStateMixin {
  int _step = 0;
  final int _totalSteps = 7;

  bool _loadingProfile = true;
  bool _saving         = false;
  String? _errorMsg;

  // ── Step 1 ────────────────────────────────────────────────────────────────
  final _nameCtrl  = TextEditingController();
  final _ageCtrl   = TextEditingController();
  final _phoneCtrl = TextEditingController();
  String? _selectedEthnicity;
  bool    _ethnicityOpen = false; 

  String? _selectedSex;
  bool    _sexOpen = false;

  final Map<String, String> _ethnicityMap = {
    'White / Caucasian':        'white',
    'Black African':            'african',
    'African American':         'african_american',
    'Hispanic / Latino':        'hispanic',
    'Asian':                    'asian',
    'South Asian':              'south_asian',
    'Middle Eastern':           'middle_eastern',
    'Mixed / Other':            'mixed',
    'Prefer not to say':        'prefer_not',
  };

  // ── Step 2 ────────────────────────────────────────────────────────────────
  final _heightCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();
  double? _serverBmi;

  // ── Step 3 ────────────────────────────────────────────────────────────────
  bool? _skinChanges;

  // ── Step 4 ────────────────────────────────────────────────────────────────
  final _cycleLengthCtrl    = TextEditingController();
  final _periodsPerYearCtrl = TextEditingController();
  String? _cycleRegularity;

  // ── Step 5 ────────────────────────────────────────────────────────────────
  String? _selectedWearable;
  final List<Map<String, dynamic>> _wearables = [
    {'label': 'No wearable — skip', 'icon': Icons.block,           'value': 'none'},
    {'label': 'Apple Watch',       'icon': Icons.watch,            'value': 'apple_watch'},
    {'label': 'Fitbit',            'icon': Icons.fitness_center,   'value': 'fitbit'},
    {'label': 'Garmin',            'icon': Icons.directions_run,   'value': 'garmin'},
    {'label': 'Oura Ring',         'icon': Icons.circle_outlined,  'value': 'oura_ring'},
    {'label': 'WHOOP',             'icon': Icons.favorite_border,  'value': 'whoop'},
  ];

  // ── Step 6: embedded rPPG ─────────────────────────────────────────────────
  // Camera
  CameraController? _cam;
  bool _camReady = false;

  // Phase: ready | countdown | capturing | processing | results | error
  String _rppgPhase = 'ready';

  // Signal
  final List<double> _greenSig  = [];
  final List<double> _redSig    = [];
  final List<int>    _frameTsMs = [];
  int  _facePresentFrames = 0;
  bool get _faceDetected  => _facePresentFrames > 10;

  // Countdown
  int    _countdown      = 3;
  Timer? _countdownTimer;

  // Capture
  Timer? _captureTimer;
  int    _captureSeconds = 0;
  static const int _targetSeconds = 60; // 1-min baseline

  double _sigQualityPct  = 0;
  int    _sigFrameCount  = 0;

  // Rolling signal-quality samples — the final verdict averages these.
  final List<double> _qualitySamples = [];
  double get _avgQuality => _qualitySamples.isEmpty
      ? 0
      : _qualitySamples.reduce((a, b) => a + b) / _qualitySamples.length;

  // Results
  double _rmssd    = 0;
  double _sdnn     = 0;
  double _lfHf     = 0;
  double _hr       = 0;
  double _asi      = 0;
  String _quality  = 'poor';
  int    _retakeCount = 0;
  static const int _maxRetakes = 2;

  // API
  bool    _rppgSaving    = false;
  bool    _rppgSaved     = false;
  String? _rppgSaveError;

  // Animation
  late AnimationController _pulseCtrl;
  late Animation<double>   _pulseAnim;
  late AnimationController _countAnim;

  // ── Step 7 ────────────────────────────────────────────────────────────────
  final _stateCtrl = TextEditingController();
  final _lgaCtrl   = TextEditingController();
  List<Map<String, dynamic>> _phcList      = [];
  List<Map<String, dynamic>> _stateOptions = [];
  bool                       _loadingStates = false;
  bool                       _loadingPhc   = false;
  String?                    _phcError;
  String?                    _selectedPhcId;
  String?                    _selectedPhcName;
  String?                    _phcBlockedMsg;

  // ── Step 7 (direct patients): emergency hospital picker ────────────────────
  bool? _isDirect;                    // null = still loading /direct/status/
  bool  _step7Loaded = false;
  bool  _loadingHospitals = false;
  String? _hospitalsError;
  List<Map<String, dynamic>> _hospitals = [];
  int   _hospitalsTotal = 0;
  final _hospitalSearchCtrl = TextEditingController();
  Timer? _hospitalSearchDebounce;
  final List<Map<String, dynamic>> _selectedHospitals = [];

  // ── progress ──────────────────────────────────────────────────────────────
  double get _progress => _step >= 5 ? 1.0 : (_step + 1) / 5;
  int    get _percent  => (_progress * 100).round();

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 900));
    _pulseAnim = Tween<double>(begin: 1.0, end: 1.18).animate(
        CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));
    _pulseCtrl.repeat(reverse: true);
    _countAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));
    _loadProfile();
    _loadStates();
    _loadDirectStatus();
  }

  /// Direct patients pick emergency hospitals (national directory) instead of
  /// a PHC — same branch as web's Step7Route.
  Future<void> _loadDirectStatus() async {
    try {
      final data = await ApiService.getDirectStatus();
      if (mounted) setState(() => _isDirect = data['is_direct'] == true);
    } catch (_) {
      if (mounted) setState(() => _isDirect = false);
    }
  }

  /// Canonical states + LGAs from GET /centers/lga/ — same source the web
  /// onboarding dropdowns use, so values sent to /centers/phc/ always match.
  Future<void> _loadStates() async {
    setState(() => _loadingStates = true);
    try {
      final result = await ApiService.getLgaStates();
      final data = result['data'];
      List<Map<String, dynamic>> states = [];
      if (data is Map && data['states'] is List) {
        states = (data['states'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
      if (mounted) setState(() => _stateOptions = states);
    } catch (_) {
      // Non-fatal — free-text fallback still lets users search by name.
    } finally {
      if (mounted) setState(() => _loadingStates = false);
    }
  }

  /// LGAs belonging to the currently selected state (empty if none picked).
  List<String> get _lgaOptions {
    final stateName = _stateCtrl.text.trim();
    if (stateName.isEmpty) return const [];
    for (final s in _stateOptions) {
      if ((s['state_name'] as String?)?.trim() == stateName) {
        final lgas = s['lgas'] as List? ?? const [];
        return lgas
            .map((l) => (l as Map)['name']?.toString().trim() ?? '')
            .where((n) => n.isNotEmpty)
            .toList();
      }
    }
    return const [];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_step == 0) {
      final args = ModalRoute.of(context)?.settings.arguments;
      if (args is Map) {
        final resume = (args['onboarding_step'] as num?)?.toInt() ?? 0;
        if (resume > 0 && resume < _totalSteps) {
          setState(() => _step = resume);
        }
      }
    }
  }

  Future<void> _loadProfile() async {
    try {
      final result = await ApiService.getOnboardingProfile();
      final data   = result['data'] as Map<String, dynamic>?;
      if (data != null && mounted) {
        setState(() {
          if ((data['full_name'] as String?)?.isNotEmpty == true) {
            _nameCtrl.text = data['full_name'] as String;
          }
          if (data['age'] != null) _ageCtrl.text = data['age'].toString();
          if ((data['phone_number'] as String?)?.isNotEmpty == true) {
            _phoneCtrl.text = data['phone_number'] as String;
          }
          // Backend field is 'gender' (matches /auth/me/'s 'gender' field
          // and what dashboard.dart reads) — not 'sex'.
          if ((data['gender'] as String?)?.isNotEmpty == true) {
            _selectedSex = data['gender'] as String;
          }
          if ((data['ethnicity'] as String?)?.isNotEmpty == true) {
            final apiVal = data['ethnicity'] as String;
            _selectedEthnicity = _ethnicityMap.entries
                .firstWhere((e) => e.value == apiVal,
                    orElse: () => MapEntry('', apiVal))
                .key;
            if (_selectedEthnicity?.isEmpty == true) _selectedEthnicity = null;
          }
          if (data['height_cm'] != null) _heightCtrl.text = data['height_cm'].toString();
          if (data['weight_kg'] != null) _weightCtrl.text = data['weight_kg'].toString();
          if (data['bmi'] != null) _serverBmi = (data['bmi'] as num).toDouble();
          _skinChanges = data['has_skin_changes'] as bool?;
          if (data['cycle_length_days'] != null) {
            _cycleLengthCtrl.text = data['cycle_length_days'].toString();
          }
          if (data['periods_per_year'] != null) {
            _periodsPerYearCtrl.text = data['periods_per_year'].toString();
          }
          if ((data['cycle_regularity'] as String?)?.isNotEmpty == true) {
            _cycleRegularity = data['cycle_regularity'] as String;
          }
          if ((data['selected_wearable'] as String?)?.isNotEmpty == true) {
            _selectedWearable = data['selected_wearable'] as String;
          }
          if ((data['state'] as String?)?.isNotEmpty == true) {
            _stateCtrl.text = data['state'] as String;
          }
          if ((data['lga'] as String?)?.isNotEmpty == true) {
            _lgaCtrl.text = data['lga'] as String;
          }
          if ((data['registered_hcc'] as String?)?.isNotEmpty == true) {
            _selectedPhcId = data['registered_hcc'] as String;
          }
          if ((data['registered_hcc_detail'] as Map?)?['name'] != null) {
            _selectedPhcName = data['registered_hcc_detail']['name'] as String;
          }
        });
      }
    } catch (_) {}
    finally {
      if (mounted) setState(() => _loadingProfile = false);
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose(); _ageCtrl.dispose(); _phoneCtrl.dispose();
    _heightCtrl.dispose(); _weightCtrl.dispose();
    _cycleLengthCtrl.dispose(); _periodsPerYearCtrl.dispose();
    _stateCtrl.dispose(); _lgaCtrl.dispose();
    _hospitalSearchCtrl.dispose();
    _hospitalSearchDebounce?.cancel();
    _captureTimer?.cancel(); _countdownTimer?.cancel();
    _cam?.stopImageStream(); _cam?.dispose();
    _pulseCtrl.dispose(); _countAnim.dispose();
    super.dispose();
  }

  // ── camera ────────────────────────────────────────────────────────────────

  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw Exception('No cameras');
      final front = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );
      _cam = CameraController(front, ResolutionPreset.medium,
          enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      await _cam!.initialize();
      if (!mounted) return;
      setState(() => _camReady = true);
      _cam!.startImageStream(_onFrame);
    } catch (_) {
      if (mounted) setState(() => _rppgPhase = 'error');
    }
  }

  void _disposeCamera() {
    _cam?.stopImageStream();
    _cam?.dispose();
    _cam = null;
    _camReady = false;
  }

  void _onFrame(CameraImage image) {
    if (!mounted) return;
    try {
      final yP = image.planes[0];
      final uP = image.planes.length > 1 ? image.planes[1] : null;
      final vP = image.planes.length > 2 ? image.planes[2] : null;
      double sumG = 0, sumR = 0; int count = 0;
      const step = 8;
      for (int row = 0; row < image.height; row += step) {
        for (int col = 0; col < image.width; col += step) {
          final yIdx = row * yP.bytesPerRow + col;
          if (yIdx >= yP.bytes.length) continue;
          final y = yP.bytes[yIdx].toDouble();
          double u = 128, v = 128;
          if (uP != null && vP != null) {
            final uvIdx = (row ~/ 2) * uP.bytesPerRow + (col ~/ 2);
            if (uvIdx < uP.bytes.length) {
              u = uP.bytes[uvIdx].toDouble();
              v = vP.bytes[uvIdx].toDouble();
            }
          }
          sumG += (y - 0.344 * (u - 128) - 0.714 * (v - 128)).clamp(0, 255);
          sumR += (y + 1.402 * (v - 128)).clamp(0, 255);
          count++;
        }
      }
      if (count == 0) return;
      final mG = sumG / count, mR = sumR / count;
      if (mG > 70 && mG < 190) {
        _facePresentFrames = (_facePresentFrames + 1).clamp(0, 60);
      } else {
        _facePresentFrames = (_facePresentFrames - 2).clamp(0, 60);
      }
      if (_rppgPhase == 'capturing') {
        _greenSig.add(mG); _redSig.add(mR);
        _frameTsMs.add(DateTime.now().millisecondsSinceEpoch);
        _sigFrameCount++;
        if (_sigFrameCount % 30 == 0 && mounted) {
          final q = _estSigQuality();
          _qualitySamples.add(q);
          setState(() => _sigQualityPct = q);
        }
      }
      if (_rppgPhase == 'ready' && mounted) setState(() {});
    } catch (_) {}
  }

  // ── capture flow ──────────────────────────────────────────────────────────

  void _onStartPressed() {
    if (_rppgPhase != 'ready') return;
    setState(() { _rppgPhase = 'countdown'; _countdown = 3; });
    _countAnim.forward(from: 0);
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      if (_countdown <= 1) {
        t.cancel();
        _beginCapture();
      } else {
        setState(() => _countdown--);
        _countAnim.forward(from: 0);
      }
    });
  }

  void _beginCapture() {
    _greenSig.clear(); _redSig.clear(); _frameTsMs.clear();
    _qualitySamples.clear();
    _sigFrameCount = 0; _sigQualityPct = 0;
    setState(() { _rppgPhase = 'capturing'; _captureSeconds = 0; });
    _captureTimer?.cancel();
    _captureTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      setState(() => _captureSeconds++);
      if (_captureSeconds >= _targetSeconds) { t.cancel(); _stopCapture(); }
    });
  }

  void _stopCapture() {
    _captureTimer?.cancel();
    setState(() => _rppgPhase = 'processing');
    _processSignal();
  }

  void _processSignal() async {
    await Future.microtask(() {});
    try {
      if (_greenSig.length < 60) {
        _rmssd = 0; _sdnn = 0; _lfHf = 1.5;
        _hr = 0; _asi = 1.0; _quality = 'poor';
        if (mounted) setState(() => _rppgPhase = 'results');
        return;
      }
      final fs      = _estFps();
      final filt    = _bandpass(_greenSig, fs);
      final norm    = _normalise(filt);
      final peaks   = _detectPeaks(norm, fs);
      final rawRr   = _peaksToRr(peaks, fs);
      final rr      = _cleanRr(rawRr);
      _rmssd    = _calcRmssd(rr);
      _sdnn     = _calcSdnn(rr);
      _lfHf     = _calcLfHf(rr, fs);
      _hr       = _calcHr(rr);
      _asi      = _calcAsi(_rmssd, _sdnn, _lfHf);
      _quality  = _assessQuality(rawRr, rr, fs);
    } catch (_) { _quality = 'poor'; }
    if (mounted) setState(() => _rppgPhase = 'results');
  }

  void _retake() {
    if (_retakeCount >= _maxRetakes) return;
    setState(() {
      _retakeCount++;
      _rppgPhase     = 'ready';
      _rppgSaved     = false;
      _rppgSaveError = null;
    });
  }

  void _resetRppg() {
    _captureTimer?.cancel(); _countdownTimer?.cancel();
    _greenSig.clear(); _redSig.clear(); _frameTsMs.clear();
    _sigFrameCount = 0; _sigQualityPct = 0; _facePresentFrames = 0;
    _rppgSaved = false; _rppgSaveError = null;
    _disposeCamera();
    setState(() { _rppgPhase = 'ready'; _camReady = false; });
    _initCamera();
  }

  Future<void> _saveRppgBaseline() async {
    if (_rppgSaving) return;
    setState(() { _rppgSaving = true; _rppgSaveError = null; });
    try {
      // 1. Log the rPPG session (temperature/EDA are not camera-measurable)
      await ApiService.logRppgSession(
        rmssd: _rmssd.clamp(5.0, 300.0),
        asi: _asi.clamp(0.0, 1.0),
        meanTemp: 33.5,
        meanEda: 0.5,
        sessionType: 'baseline', sessionQuality: _quality,
      );
      // 2. Trigger rPPG predictions
      await Future.wait([
        ApiService.predictRppgMetabolicCardio(),
        ApiService.predictRppgStressReproductive(),
        ApiService.predictRppgAnomaly(),
      ]);
      // 3. Escalate rPPG risks
      final rppgPreds = <String, dynamic>{
        'RMSSD':                  _rmssd,
        'session_quality':        _quality,
        'Autonomic_Stress_Index': _asi,
      };
      ApiService.escalateRppg(rppgPreds); // fire and forget
      // 4. Trigger comprehensive prediction
      ApiService.triggerComprehensivePrediction(); // fire and forget
      if (mounted) setState(() { _rppgSaved = true; _rppgSaving = false; });
    } catch (_) {
      if (mounted) {
        setState(() {
        _rppgSaveError = 'Could not save session. Please try again.';
        _rppgSaving    = false;
      });
      }
    }
  }

  // ── DSP ───────────────────────────────────────────────────────────────────

  double _estFps() {
    if (_frameTsMs.length < 2) return 30.0;
    return (_frameTsMs.length - 1) /
        ((_frameTsMs.last - _frameTsMs.first) / 1000.0);
  }

  List<double> _bandpass(List<double> s, double fs) {
    final dt = 1.0 / fs;
    final aHp = (1.0 / (2 * math.pi * 0.7)) / ((1.0 / (2 * math.pi * 0.7)) + dt);
    final hp = <double>[];
    double prev = s[0], prevHp = 0;
    for (int i = 0; i < s.length; i++) {
      final h = aHp * (prevHp + s[i] - prev);
      hp.add(h); prev = s[i]; prevHp = h;
    }
    final aLp = dt / ((1.0 / (2 * math.pi * 4.0)) + dt);
    final lp = <double>[];
    double pLp = hp[0];
    for (final v in hp) { pLp += aLp * (v - pLp); lp.add(pLp); }
    return lp;
  }

  List<double> _normalise(List<double> s) {
    final mean = s.reduce((a, b) => a + b) / s.length;
    final std  = math.sqrt(
        s.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) / s.length);
    if (std < 1e-6) return s.map((_) => 0.0).toList();
    return s.map((v) => (v - mean) / std).toList();
  }

  List<int> _detectPeaks(List<double> s, double fs) {
    final minD = (fs * 0.4).round();
    final p = <int>[];
    for (int i = 1; i < s.length - 1; i++) {
      if (s[i] > s[i - 1] && s[i] > s[i + 1]) {
        if (p.isEmpty || i - p.last >= minD) {
          p.add(i);
        } else if (s[i] > s[p.last]) {
          p[p.length - 1] = i;
        }
      }
    }
    return p;
  }

  List<double> _peaksToRr(List<int> peaks, double fs) {
    final rr = <double>[];
    for (int i = 1; i < peaks.length; i++) {
      final ms = (peaks[i] - peaks[i - 1]) / fs * 1000.0;
      if (ms >= 300 && ms <= 2000) rr.add(ms);
    }
    return rr;
  }

  double _calcRmssd(List<double> rr) {
    if (rr.length < 2) return 0;
    double s = 0;
    for (int i = 1; i < rr.length; i++) { final d = rr[i] - rr[i - 1]; s += d * d; }
    return math.sqrt(s / (rr.length - 1));
  }

  double _calcSdnn(List<double> rr) {
    if (rr.isEmpty) return 0;
    final mean = rr.reduce((a, b) => a + b) / rr.length;
    return math.sqrt(rr.map((v) => (v - mean) * (v - mean))
            .reduce((a, b) => a + b) / rr.length);
  }

  double _calcLfHf(List<double> rr, double fs) {
    if (rr.length < 8) return 1.5;
    final mid = rr.length ~/ 2;
    final hfV = _variance(rr.sublist(mid));
    if (hfV < 1e-6) return 1.5;
    return (_variance(rr.sublist(0, mid)) / hfV).clamp(0.5, 10.0);
  }

  double _variance(List<double> d) {
    if (d.isEmpty) return 0;
    final mean = d.reduce((a, b) => a + b) / d.length;
    return d.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) / d.length;
  }

  double _calcHr(List<double> rr) {
    if (rr.isEmpty) return 0;
    return 60000.0 / (rr.reduce((a, b) => a + b) / rr.length);
  }

  double _calcAsi(double rmssd, double sdnn, double lfHf) {
    if (rmssd < 1) return 1.0;
    return ((50.0 / rmssd).clamp(0.1, 2.0) + (lfHf / 5.0).clamp(0.0, 0.5))
        .clamp(0.0, 1.58);
  }

  double _estSigQuality() {
    if (_greenSig.length < 90) return 0;
    final fs = _estFps();
    final r = _greenSig.length > 300
        ? _greenSig.sublist(_greenSig.length - 300)
        : _greenSig;
    final x = _normalise(_bandpass(r, fs));
    final minLag = (fs * 0.4).round();
    final maxLag = (fs * 1.5).round();
    if (x.length <= maxLag + 10) return 0;
    double c0 = 0;
    for (final v in x) {
      c0 += v * v;
    }
    if (c0 < 1e-6) return 0;
    double best = 0;
    for (int lag = minLag; lag <= maxLag; lag++) {
      double c = 0;
      for (int i = 0; i < x.length - lag; i++) {
        c += x[i] * x[i + lag];
      }
      final value = c / c0;
      if (value > best) best = value;
    }
    return best.clamp(0.0, 1.0);
  }

  List<double> _cleanRr(List<double> rr) {
    if (rr.length < 5) return rr;
    final sorted = [...rr]..sort();
    final median = sorted[sorted.length ~/ 2];
    return rr.where((v) => (v - median).abs() <= median * 0.25).toList();
  }

  String _assessQuality(List<double> raw, List<double> clean, double fs) {
    final keptRatio = raw.isEmpty ? 0.0 : clean.length / raw.length;
    final ok = fs >= 15 &&
        _avgQuality >= 0.4 &&
        clean.length >= 60 &&
        keptRatio >= 0.75 &&
        _rmssd >= 5 && _rmssd <= 200;
    return ok ? 'good' : 'poor';
  }

  double _estLiveRmssd() {
    if (_greenSig.length < 60) return 0;
    final r = _greenSig.length > 300
        ? _greenSig.sublist(_greenSig.length - 300) : _greenSig;
    final fs = _estFps();
    return _calcRmssd(_peaksToRr(_detectPeaks(_normalise(_bandpass(r, fs)), fs), fs));
  }

  double _estLiveHr() {
    if (_greenSig.length < 60) return 0;
    final r  = _greenSig.length > 300
        ? _greenSig.sublist(_greenSig.length - 300) : _greenSig;
    final fs = _estFps();
    return _calcHr(_peaksToRr(_detectPeaks(_normalise(_bandpass(r, fs)), fs), fs));
  }

  String _fmt(int s) {
    final m = s ~/ 60, sec = s % 60;
    return '${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }

  // ── navigation ────────────────────────────────────────────────────────────

  Future<void> _next() async {
    setState(() { _errorMsg = null; _saving = true; });
    try {
      final ok = await _saveCurrentStep();
      if (!ok || !mounted) return;
      if (_step < _totalSteps - 1) {
        // Dispose camera when leaving Step 6
        if (_step == 5) _disposeCamera();
        setState(() => _step++);
      } else {
        await _complete();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _back() {
    if (_step > 0) {
      // Reset rPPG when backing out of Step 6
      if (_step == 5) {
        _captureTimer?.cancel(); _countdownTimer?.cancel();
        _disposeCamera();
        setState(() {
          _rppgPhase = 'ready'; _camReady = false;
          _rppgSaved = false; _rppgSaveError = null;
        });
        _initCamera();
      }
      setState(() { _step--; _errorMsg = null; });
    }
  }

  Future<bool> _saveCurrentStep() async {
    switch (_step) {
      case 0: return _saveStep1();
      case 1: return _saveStep2();
      case 2: return _saveStep3();
      case 3: return _saveStep4();
      case 4: return _saveStep5();
      case 5: return _saveStep6();
      case 6: return _saveStep7();
      default: return true;
    }
  }

  Future<bool> _saveStep1() async {
    final name = _nameCtrl.text.trim();
    final age  = int.tryParse(_ageCtrl.text.trim());
    final eth  = _selectedEthnicity != null ? _ethnicityMap[_selectedEthnicity] : null;
    final phone = _phoneCtrl.text.trim();
    // Backend field is 'gender' (matches /auth/me/'s 'gender' field
    // and what dashboard.dart reads) — not 'sex'.
    final ok = _handleResult(await ApiService.saveOnboardingStep(1, {
      if (name.isNotEmpty)  'full_name':    name,
      if (age != null)      'age':          age,
      if (phone.isNotEmpty) 'phone_number': phone,
      if (_selectedSex != null) 'gender': _selectedSex,
      if (eth != null)      'ethnicity':    eth,
    }));
    if (ok && _selectedSex != null) {
      (await SharedPreferences.getInstance())
          .setString('user_sex', _selectedSex!);
    }
    return ok;
  }

  Future<bool> _saveStep2() async {
    final h = double.tryParse(_heightCtrl.text.trim());
    final w = double.tryParse(_weightCtrl.text.trim());
    final result = await ApiService.saveOnboardingStep(2, {
      if (h != null) 'height_cm': h,
      if (w != null) 'weight_kg': w,
    });
    if (ApiService.isSuccess(result)) {
      final data = result['data'] as Map<String, dynamic>?;
      if (data?['bmi'] != null && mounted) {
        setState(() => _serverBmi = (data!['bmi'] as num).toDouble());
      }
    }
    return _handleResult(result);
  }

  Future<bool> _saveStep3() async {
    if (_skinChanges == null) {
      setState(() => _errorMsg = 'Please select Yes or No.'); return false;
    }
    return _handleResult(await ApiService.saveOnboardingStep(3,
        {'has_skin_changes': _skinChanges}));
  }

  Future<bool> _saveStep4() async {
    final cycleLen = int.tryParse(_cycleLengthCtrl.text.trim());
    final periods  = int.tryParse(_periodsPerYearCtrl.text.trim());
    return _handleResult(await ApiService.saveOnboardingStep(4, {
      if (cycleLen != null)         'cycle_length_days': cycleLen,
      if (periods  != null)         'periods_per_year':  periods,
      if (_cycleRegularity != null) 'cycle_regularity':  _cycleRegularity,
    }));
  }

  Future<bool> _saveStep5() async =>
      _handleResult(await ApiService.saveOnboardingStep(5,
          {'selected_wearable': _selectedWearable ?? 'none'}));

  Future<bool> _saveStep6() async {
    if (!_rppgSaved) return true; // skip
    return _handleResult(await ApiService.saveOnboardingRppg({
      'baseline_captured':     true,
      'RMSSD':                  _rmssd,
      'SDNN':                   _sdnn,
      'LF_HF':                  _lfHf,
      'heart_rate':             _hr,
      'Autonomic_Stress_Index': _asi,
      'session_quality':        _quality,
    }));
  }

  Future<bool> _saveStep7() async {
    // Direct patients: step 7 = emergency hospital picks (PUT replaces the
    // selection server-side; /direct/complete/ requires ≥1 pick).
    if (_isDirect == true) {
      if (_selectedHospitals.isEmpty) {
        setState(() => _errorMsg =
            'Please select at least one emergency hospital.');
        return false;
      }
      final ids = _selectedHospitals
          .map((h) => (h['id'] as num).toInt())
          .toList();
      final result = await ApiService.updateEmergencyHospitals(ids);
      return _handleResult(result);
    }
    final state = _stateCtrl.text.trim();
    final lga = _lgaCtrl.text.trim();
    // Previously this returned early whenever no PHC was tapped — which also
    // silently discarded the state/LGA the user had typed, so the hospital
    // step "didn't save" at all. Now we persist whatever was provided.
    if (_selectedPhcId == null && state.isEmpty && lga.isEmpty) return true;
    setState(() => _phcBlockedMsg = null);
    final result = await ApiService.saveOnboardingStep(7, {
      if (state.isNotEmpty) 'state': state,
      if (lga.isNotEmpty) 'lga': lga,
      if (_selectedPhcId != null) 'registered_hcc': _selectedPhcId,
    });
    final code = result['_statusCode'] as int? ?? 0;
    if (code == 400) {
      final msg = (result['message'] as String?) ?? '';
      if (msg.toLowerCase().contains('active case')) {
        setState(() => _phcBlockedMsg = msg);
        return true;
      }
    }
    return _handleResult(result);
  }

  Future<void> _complete() async {
    final result = _isDirect == true
        ? await ApiService.completeDirectOnboarding()
        : await ApiService.completeOnboarding();
    if (ApiService.isSuccess(result) && mounted) {
      Navigator.pushReplacementNamed(context, AppRoutes.dashboard);
    } else {
      setState(() => _errorMsg =
          (result['message'] as String?) ?? 'Could not complete onboarding.');
    }
  }

  bool _handleResult(Map<String, dynamic> result) {
    if (!ApiService.isSuccess(result)) {
      final errors = result['errors'] as Map<String, dynamic>?;
      String msg = (result['message'] as String?) ?? 'Please check your inputs.';
      if (errors != null && errors.isNotEmpty) {
        final first = errors.values.first;
        msg = first is List ? (first.first as String? ?? msg) : first.toString();
      }
      if (mounted) setState(() => _errorMsg = msg);
      return false;
    }
    return true;
  }

  Future<void> _fetchPhcs() async {
    final state = _stateCtrl.text.trim();
    if (state.isEmpty) {
      setState(() => _phcError = 'Please enter your state first.'); return;
    }
    setState(() { _loadingPhc = true; _phcError = null; _phcList = []; });
    try {
      final result = await ApiService.getPhcList(
          state: state, lga: _lgaCtrl.text.trim());
      if (!mounted) return;
      final data = result['data'];
      List<Map<String, dynamic>> list = [];
      if (data is List) {
        list = data.map((e) => e as Map<String, dynamic>).toList();
      } else if (data is Map && data['results'] is List) {
        list = (data['results'] as List)
            .map((e) => e as Map<String, dynamic>).toList();
      }
      setState(() {
        if (list.isEmpty) {
          _phcError = 'No health centres found. Try a different state or LGA.';
        } else { _phcList = list; }
      });
    } catch (_) {
      if (mounted) {
        setState(() =>
          _phcError = 'Could not load centres. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _loadingPhc = false);
    }
  }

  void _clearPhcResults() {
    _phcList = [];
    _selectedPhcId = null;
    _selectedPhcName = null;
    _phcError = null;
    _phcBlockedMsg = null;
  }

  InputDecoration _dropdownDecoration() => InputDecoration(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: AppColors.inputBorder)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: AppColors.inputBorder)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: AppColors.primary, width: 1.5)),
      );

  /// Canonical state dropdown — writes to _stateCtrl, clears _lgaCtrl, then
  /// invokes [onChanged] so each step-7 variant can reset its own results.
  Widget _stateDropdown({required void Function() onChanged}) =>
      Builder(builder: (_) {
        final current = _stateCtrl.text.trim();
        final names = _stateOptions
            .map((s) => (s['state_name'] as String?)?.trim() ?? '')
            .where((n) => n.isNotEmpty)
            .toList();
        // Keep a previously-saved non-canonical value selectable.
        if (current.isNotEmpty && !names.contains(current)) {
          names.insert(0, current);
        }
        return DropdownButtonFormField<String>(
          isExpanded: true,
          value: current.isEmpty ? null : current,
          hint: Text(_loadingStates ? 'Loading states…' : 'Select your state',
              style: TextStyle(fontSize: 14, color: AppColors.textHint)),
          decoration: _dropdownDecoration(),
          items: names
              .map((n) => DropdownMenuItem(
                  value: n,
                  child: Text(n,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14))))
              .toList(),
          onChanged: _loadingStates
              ? null
              : (v) {
                  if (v == null) return;
                  setState(() {
                    _stateCtrl.text = v;
                    _lgaCtrl.clear();
                    onChanged();
                  });
                },
        );
      });

  /// LGA dropdown scoped to the selected state — writes to _lgaCtrl.
  Widget _lgaDropdown({required void Function() onChanged}) =>
      Builder(builder: (_) {
        final current = _lgaCtrl.text.trim();
        final options = _lgaOptions;
        final items = <String>['', ...options];
        if (current.isNotEmpty && !options.contains(current)) {
          items.insert(1, current);
        }
        final hasState = _stateCtrl.text.trim().isNotEmpty;
        return DropdownButtonFormField<String>(
          isExpanded: true,
          value: hasState ? current : null,
          hint: Text(
              hasState ? 'All LGAs in ${_stateCtrl.text.trim()}' : 'Select a state first',
              style: TextStyle(fontSize: 14, color: AppColors.textHint)),
          decoration: _dropdownDecoration(),
          items: items
              .map((n) => DropdownMenuItem(
                  value: n,
                  child: Text(
                      n.isEmpty
                          ? 'All LGAs in ${_stateCtrl.text.trim()}'
                          : n,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14))))
              .toList(),
          onChanged: hasState
              ? (v) {
                  if (v == null) return;
                  setState(() {
                    _lgaCtrl.text = v;
                    onChanged();
                  });
                }
              : null,
        );
      });

  // ── Step 7 (direct): emergency hospitals ──────────────────────────────────

  /// Runs once when the hospital picker is first shown: restores existing
  /// picks, then loads the first page of the directory.
  void _onEnterHospitalStep() {
    _step7Loaded = true;
    _restoreHospitalPicks();
    _fetchHospitals();
  }

  Future<void> _restoreHospitalPicks() async {
    try {
      final picks = await ApiService.getEmergencyHospitals();
      if (!mounted || picks.isEmpty) return;
      setState(() {
        _selectedHospitals
          ..clear()
          ..addAll(picks.map((p) {
            final h = p['hospital'];
            if (h is Map) {
              return Map<String, dynamic>.from(h);
            }
            return {
              'id': p['hospital_id'],
              'name': p['hospital_name'],
              'level': p['hospital_level'],
              'state_name': p['hospital_state'],
              'lga_name': p['hospital_lga'],
            };
          }).where((h) => h['id'] != null));
      });
    } catch (_) {}
  }

  void _onHospitalLocationChanged() {
    _hospitals = [];
    _hospitalsTotal = 0;
    _hospitalsError = null;
    _fetchHospitals();
  }

  void _onHospitalSearchChanged(String value) {
    _hospitalSearchDebounce?.cancel();
    _hospitalSearchDebounce = Timer(const Duration(milliseconds: 400), () {
      _hospitals = [];
      _fetchHospitals();
    });
  }

  Future<void> _fetchHospitals() async {
    if (_isDirect != true) return;
    setState(() {
      _loadingHospitals = true;
      _hospitalsError = null;
    });
    try {
      final res = await ApiService.listDirectHospitals(
        stateName: _stateCtrl.text.trim(),
        lgaName: _lgaCtrl.text.trim(),
        search: _hospitalSearchCtrl.text.trim(),
        page: 1,
        pageSize: 30,
      );
      if (!mounted) return;
      setState(() {
        _hospitals = (res['results'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _hospitalsTotal = (res['count'] as num?)?.toInt() ?? _hospitals.length;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _hospitalsError =
            'Could not load hospitals. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _loadingHospitals = false);
    }
  }

  bool _isHospitalSelected(Map<String, dynamic> h) => _selectedHospitals
      .any((s) => s['id'] == h['id']);

  void _toggleHospital(Map<String, dynamic> h) {
    setState(() {
      if (_isHospitalSelected(h)) {
        _selectedHospitals.removeWhere((s) => s['id'] == h['id']);
      } else if (_selectedHospitals.length < 3) {
        _selectedHospitals.add(h);
      } else {
        _errorMsg = 'You can select a maximum of 3 emergency hospitals.';
      }
    });
  }

  // ── build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (_loadingProfile) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // Step 6 gets its own scaffold (needs full width for camera)
    if (_step == 5) return _buildStep6Scaffold();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 20),
            _buildProgressBar(),
            const SizedBox(height: 24),
            Expanded(child: _buildStep()),
          ]),
        ),
      ),
    );
  }

  // ── Step 6 scaffold ───────────────────────────────────────────────────────

  Widget _buildStep6Scaffold() {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
          onPressed: _back,
        ),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('HRV Baseline (1 min)',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                  color: AppColors.textDark)),
          Text('Remote photoplethysmography · Step 6 of 7',
              style: TextStyle(fontSize: 11, color: AppColors.textMedium)),
        ]),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(6),
          child: LinearProgressIndicator(
            value: _progress, minHeight: 6,
            backgroundColor: AppColors.cardBorder,
            valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
          ),
        ),
      ),
      body: SafeArea(child: _buildRppgBody()),
    );
  }

  Widget _buildRppgBody() {
    switch (_rppgPhase) {
      case 'ready':      return _buildRppgReady();
      case 'countdown':  return _buildRppgCountdown();
      case 'capturing':  return _buildRppgCapturing();
      case 'processing': return _buildRppgProcessing();
      case 'results':    return _buildRppgResults();
      case 'error':      return _buildRppgError();
      default:           return _buildRppgReady();
    }
  }

  // ── 6a: ready (camera live + Start button) ────────────────────────────────

  Widget _buildRppgReady() {
    return Column(children: [
      _buildCameraPreview(
        overlay: Stack(children: [
          CustomPaint(
            painter: _FaceFramePainter(
                color: _faceDetected ? AppColors.riskLow : Colors.white),
          ),
          Positioned(
            top: 12, right: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                  color: Colors.black54, borderRadius: BorderRadius.circular(20)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                  _faceDetected ? Icons.check_circle_outline : Icons.face_outlined,
                  size: 13,
                  color: _faceDetected ? AppColors.riskLow : Colors.white70,
                ),
                const SizedBox(width: 5),
                Text(
                  _faceDetected ? 'Face detected' : 'Position face',
                  style: TextStyle(
                      fontSize: 11,
                      color: _faceDetected ? AppColors.riskLow : Colors.white70,
                      fontWeight: FontWeight.w600),
                ),
              ]),
            ),
          ),
        ]),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // prep chips
              const Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                _PrepChip(icon: Icons.timer_outlined,              label: '1 min'),
                _PrepChip(icon: Icons.wb_sunny_outlined,           label: 'Even light'),
                _PrepChip(icon: Icons.straighten,                  label: '20–40 cm'),
                _PrepChip(icon: Icons.do_not_touch_outlined,       label: 'Stay still'),
              ]),

              // instruction card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                    color: (_faceDetected ? AppColors.riskLow : AppColors.warningAmber)
                        .withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: (_faceDetected
                                ? AppColors.riskLow : AppColors.warningAmber)
                            .withOpacity(0.3))),
                child: Row(children: [
                  Icon(
                    _faceDetected
                        ? Icons.check_circle_outline : Icons.info_outline,
                    color: _faceDetected
                        ? AppColors.riskLow : AppColors.warningAmber,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _faceDetected
                          ? 'Great — face is in frame. Tap Start when ready.'
                          : 'Position your face in the frame, then tap Start.',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _faceDetected
                              ? AppColors.riskLow : AppColors.warningAmber),
                    ),
                  ),
                ]),
              ),

              // Start button
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _camReady ? _onStartPressed : null,
                  icon: const Icon(Icons.play_circle_filled,
                      color: Colors.white, size: 22),
                  label: const Text(
                    'Start 1-Minute HRV Capture',
                    style: TextStyle(color: Colors.white,
                        fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        _camReady ? AppColors.primary : AppColors.textLight,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                  ),
                ),
              ),

              if (!_camReady)
                Text('Opening camera…',
                    style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
              const SizedBox(height: 12),
              TextButton(
                onPressed: _next,
                child: Text('Skip this step',
                    style: TextStyle(
                        fontSize: 14, color: AppColors.textMedium, decoration: TextDecoration.underline)),
              ),
            ],
          ),
        ),
      ),
    ]);
  }

  // ── 6b: countdown ─────────────────────────────────────────────────────────

  Widget _buildRppgCountdown() {
    return Column(children: [
      _buildCameraPreview(
        overlay: Container(
          color: Colors.black54,
          child: Center(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              ScaleTransition(
                scale: Tween<double>(begin: 0.4, end: 1.0).animate(
                    CurvedAnimation(parent: _countAnim, curve: Curves.elasticOut)),
                child: Text('$_countdown',
                    style: const TextStyle(
                        fontSize: 128, fontWeight: FontWeight.w900,
                        color: Colors.white,
                        shadows: [Shadow(blurRadius: 20, color: Colors.black45)])),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.85),
                    borderRadius: BorderRadius.circular(20)),
                child: const Text('Stay still — capture starting…',
                    style: TextStyle(fontSize: 14,
                        fontWeight: FontWeight.w600, color: Colors.white)),
              ),
            ]),
          ),
        ),
      ),
      Expanded(
        child: Center(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            const Icon(Icons.timer_outlined, size: 32, color: AppColors.primary),
            const SizedBox(height: 10),
            Text('Capture begins in $_countdown…',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600,
                    color: AppColors.textDark)),
            const SizedBox(height: 4),
            Text('Keep your face in frame and remain still.',
                style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
          ]),
        ),
      ),
    ]);
  }

  // ── 6c: capturing ─────────────────────────────────────────────────────────

  Widget _buildRppgCapturing() {
    final progress     = _captureSeconds / _targetSeconds;
    final qualityColor = _sigQualityPct > 0.6 ? AppColors.riskLow
        : _sigQualityPct > 0.3 ? AppColors.warningAmber : AppColors.riskHigh;
    final qualityLabel = _sigQualityPct > 0.6 ? 'Good'
        : _sigQualityPct > 0.3 ? 'Fair' : 'Poor';

    return Column(children: [
      _buildCameraPreview(
        overlay: Positioned(
          top: 12, left: 12, right: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
                color: Colors.black54, borderRadius: BorderRadius.circular(20)),
            child: Row(children: [
              const Icon(Icons.circle, size: 10, color: AppColors.riskHigh),
              const SizedBox(width: 6),
              const Text('RECORDING',
                  style: TextStyle(color: Colors.white, fontSize: 12,
                      fontWeight: FontWeight.w700, letterSpacing: 1.2)),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                    color: qualityColor.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: qualityColor)),
                child: Text('Signal: $qualityLabel',
                    style: TextStyle(color: qualityColor,
                        fontSize: 11, fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
        ),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('${_fmt(_captureSeconds)} / ${_fmt(_targetSeconds)}',
                      style: TextStyle(fontSize: 28,
                          fontWeight: FontWeight.w800, color: AppColors.textDark)),
                  AnimatedBuilder(
                    animation: _pulseAnim,
                    builder: (_, child) =>
                        Transform.scale(scale: _pulseAnim.value, child: child),
                    child: const Icon(Icons.favorite,
                        color: AppColors.riskHigh, size: 30),
                  ),
                ]),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress, minHeight: 10,
                    backgroundColor: AppColors.cardBorder,
                    valueColor:
                        const AlwaysStoppedAnimation<Color>(AppColors.primary),
                  ),
                ),
                const SizedBox(height: 16),
                if (_greenSig.length > 60)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                        color: AppColors.surfaceWhite,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.cardBorder)),
                    child: Row(children: [
                      _LiveMetric(
                          label: 'RMSSD',
                          value: _captureSeconds > 10
                              ? '~${_estLiveRmssd().toStringAsFixed(1)}ms' : '…'),
                      _LiveMetric(
                          label: 'HR est.',
                          value: _captureSeconds > 10
                              ? '~${_estLiveHr().toStringAsFixed(0)}bpm' : '…'),
                      _LiveMetric(
                          label: 'Frames',
                          value: '${_sigFrameCount}'),
                      _LiveMetric(
                          label: 'Signal',
                          value: qualityLabel,
                          color: qualityColor),
                    ]),
                  )
                else
                  Row(children: [
                    _MetricPill(label: 'Signal', value: qualityLabel, color: qualityColor),
                    const SizedBox(width: 8),
                    _MetricPill(label: 'Frames', value: '${_sigFrameCount}f',
                        color: AppColors.primary),
                    const SizedBox(width: 8),
                    _MetricPill(label: 'Time', value: '${_captureSeconds}s',
                        color: AppColors.textMedium),
                  ]),
              ]),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                    color: AppColors.warningAmber.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: AppColors.warningAmber.withOpacity(0.3))),
                child: const Row(children: [
                  Icon(Icons.warning_amber_outlined,
                      color: AppColors.warningAmber, size: 18),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Stay still — keep face in frame. '
                      'Avoid movement for accurate HRV.',
                      style: TextStyle(fontSize: 13,
                          color: AppColors.warningAmber,
                          fontWeight: FontWeight.w500),
                    ),
                  ),
                ]),
              ),
            ],
          ),
        ),
      ),
    ]);
  }

  // ── 6d: processing ────────────────────────────────────────────────────────

  Widget _buildRppgProcessing() => Center(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const CircularProgressIndicator(color: AppColors.primary),
          const SizedBox(height: 20),
          Text('Analysing signal…',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600,
                  color: AppColors.textDark)),
          const SizedBox(height: 8),
          Text('Extracting HRV metrics from ${_greenSig.length} frames',
              style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
        ]),
      );

  // ── 6e: results ───────────────────────────────────────────────────────────

  Widget _buildRppgResults() {
    final isPoor    = _quality == 'poor';
    final canRetake = isPoor && _retakeCount < _maxRetakes;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(children: [
        // quality banner
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: (isPoor ? AppColors.warningAmber : AppColors.riskLow)
                  .withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: (isPoor ? AppColors.warningAmber : AppColors.riskLow)
                      .withOpacity(0.3))),
          child: Row(children: [
            Icon(
              isPoor ? Icons.warning_amber_outlined : Icons.check_circle_outline,
              color: isPoor ? AppColors.warningAmber : AppColors.riskLow,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isPoor
                    ? 'Signal quality poor — too much movement or uneven light. Retake for reliable HRV'
                    : 'Signal quality good — HRV captured successfully',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                    color: isPoor ? AppColors.warningAmber : AppColors.riskLow),
              ),
            ),
          ]),
        ),
        const SizedBox(height: 16),

        // metrics grid
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cardBorder)),
          child: Column(children: [
            Row(children: [
              Expanded(child: _HrvBox(label: 'RMSSD',
                  value: _rmssd.toStringAsFixed(1), unit: 'ms',
                  normal: '20–50 ms', isGood: _rmssd >= 20)),
              const SizedBox(width: 10),
              Expanded(child: _HrvBox(label: 'SDNN',
                  value: _sdnn.toStringAsFixed(1), unit: 'ms',
                  normal: '30–100 ms', isGood: _sdnn >= 30)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: _HrvBox(label: 'Heart Rate',
                  value: _hr.toStringAsFixed(0), unit: 'bpm',
                  normal: '50–100 bpm', isGood: _hr >= 50 && _hr <= 100)),
              const SizedBox(width: 10),
              Expanded(child: _HrvBox(label: 'LF/HF',
                  value: _lfHf.toStringAsFixed(2), unit: 'ratio',
                  normal: '1–4 ratio', isGood: _lfHf >= 1 && _lfHf <= 4)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: _HrvBox(label: 'Stress Index',
                  value: _asi.toStringAsFixed(3), unit: 'ASI',
                  normal: '< 0.5 low', isGood: _asi < 0.5)),
              const SizedBox(width: 10),
              Expanded(child: _HrvBox(label: 'Signal Quality',
                  value: (_avgQuality * 100).clamp(0, 100).round().toString(),
                  unit: '%',
                  normal: '≥ 50% good',
                  isGood: _quality == 'good')),
            ]),
          ]),
        ),
        const SizedBox(height: 16),

        // save error
        if (_rppgSaveError != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.riskHigh.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.riskHigh.withOpacity(0.3))),
            child: Row(children: [
              const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
              const SizedBox(width: 8),
              Expanded(child: Text(_rppgSaveError!,
                  style: const TextStyle(fontSize: 13, color: AppColors.riskHigh))),
            ]),
          ),
          const SizedBox(height: 12),
        ],

        if (!_rppgSaved) ...[
          if (canRetake) ...[
            Text('Attempt ${_retakeCount + 1} of 3',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _retake,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: const BorderSide(color: AppColors.primary),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Retake',
                      style: TextStyle(color: AppColors.primary,
                          fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: _rppgSaving ? null : _saveRppgBaseline,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.warningAmber,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: _rppgSaving
                      ? const SizedBox(width: 18, height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Use anyway',
                          style: TextStyle(color: Colors.white,
                              fontWeight: FontWeight.w600)),
                ),
              ),
            ]),
          ] else ...[
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _rppgSaving ? null : _saveRppgBaseline,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: _rppgSaving
                    ? const SizedBox(width: 20, height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Save Baseline',
                        style: TextStyle(color: Colors.white,
                            fontSize: 15, fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ] else ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: AppColors.riskLow.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.riskLow.withOpacity(0.3))),
            child: const Row(children: [
              Icon(Icons.check_circle, color: AppColors.riskLow, size: 20),
              SizedBox(width: 10),
              Expanded(child: Text('Baseline saved successfully!',
                  style: TextStyle(fontSize: 14, color: AppColors.riskLow,
                      fontWeight: FontWeight.w600))),
            ]),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _saving ? null : _next,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              child: _saving
                  ? const SizedBox(width: 20, height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('Continue →',
                      style: TextStyle(color: Colors.white,
                          fontSize: 15, fontWeight: FontWeight.w600)),
            ),
          ),
        ],

        if (_errorMsg != null) ...[
          const SizedBox(height: 12),
          _buildErrorBanner(),
        ],
      ]),
    );
  }

  // ── 6f: camera error ──────────────────────────────────────────────────────

  Widget _buildRppgError() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.no_photography_outlined,
                size: 56, color: AppColors.riskHigh),
            const SizedBox(height: 16),
            Text('Camera unavailable',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700,
                    color: AppColors.textDark)),
            const SizedBox(height: 8),
            Text(
              'Please allow camera access in your device settings, '
              'then try again.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: AppColors.textMedium),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () {
                setState(() => _rppgPhase = 'ready');
                _initCamera();
              },
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  // The global theme no longer forces full width (that crashed
                  // inside unbounded rows), so restore it for this CTA.
                  minimumSize: const Size(double.infinity, 54)),
              child: const Text('Retry', style: TextStyle(color: Colors.white)),
            ),
          ]),
        ),
      );

  // ── camera preview helper ─────────────────────────────────────────────────

  Widget _buildCameraPreview({required Widget overlay}) => AspectRatio(
        aspectRatio: 3 / 4,
        child: Stack(fit: StackFit.expand, children: [
          if (_camReady && _cam != null)
            CameraPreview(_cam!)
          else
            Container(color: Colors.black,
                child: const Center(
                    child: CircularProgressIndicator(color: Colors.white))),
          overlay,
        ]),
      );

  // ── shared helpers ────────────────────────────────────────────────────────

  Widget _buildProgressBar() => Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('Step ${_step + 1} of $_totalSteps',
              style: AppTextStyles.smallText),
          Row(children: [
            Text('$_percent%', style: AppTextStyles.smallText),
            if (_step >= 5) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                    color: AppColors.riskLow.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(20)),
                child: const Text('Optional',
                    style: TextStyle(fontSize: 10, color: AppColors.riskLow,
                        fontWeight: FontWeight.w600)),
              ),
            ],
          ]),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: _progress, minHeight: 6,
            backgroundColor: AppColors.cardBorder,
            valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
          ),
        ),
      ]);

  Widget _buildErrorBanner() {
    if (_errorMsg == null) return const SizedBox();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: AppColors.riskHigh.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.riskHigh.withOpacity(0.3))),
      child: Row(children: [
        const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
        const SizedBox(width: 8),
        Expanded(child: Text(_errorMsg!,
            style: const TextStyle(fontSize: 13, color: AppColors.riskHigh))),
      ]),
    );
  }

  Widget _buildNavButtons({bool showSkip = false}) => Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _saving ? null : _back,
            icon: const Icon(Icons.arrow_back, size: 16),
            label: const Text('Back'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              side: BorderSide(color: AppColors.cardBorder),
              foregroundColor: AppColors.textDark,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _saving
              ? const Center(child: CircularProgressIndicator())
              : PrimaryButton(
                  label: showSkip ? 'Skip →' : 'Continue →',
                  onPressed: _next),
        ),
      ]);

  Widget _buildStepHeader({
    required IconData icon, required String title, required String subtitle,
  }) => Row(children: [
        Container(
          width: 44, height: 44,
          decoration: BoxDecoration(color: AppColors.primary,
              borderRadius: BorderRadius.circular(12)),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: AppTextStyles.screenTitle),
          Text(subtitle, style: AppTextStyles.screenSubtitle),
        ])),
      ]);

  Widget _buildStep() {
    switch (_step) {
      case 0: return _buildPersonalInfo();
      case 1: return _buildPhysicalMeasurements();
      case 2: return _buildSkinChanges();
      case 3: return _buildMenstrualHistory();
      case 4: return _buildWearableSetup();
      case 6:
        if (_isDirect == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (_isDirect == true) {
          if (!_step7Loaded) {
            WidgetsBinding.instance.addPostFrameCallback(
                (_) => _onEnterHospitalStep());
          }
          return _buildHospitalPicker();
        }
        return _buildPhcRegistration();
      default: return const SizedBox();
    }
  }

  // ── Steps 1–5, 7 (unchanged logic, condensed) ────────────────────────────

  Widget _buildPersonalInfo() => SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _buildStepHeader(icon: Icons.person_outline,
              title: 'Personal Info', subtitle: 'Tell us about yourself'),
          const SizedBox(height: 24),
          Text('Full Name', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          TextField(controller: _nameCtrl, style: AppTextStyles.inputText,
              decoration: const InputDecoration(hintText: 'Your name')),
          const SizedBox(height: 18),
          Text('Age', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          TextField(controller: _ageCtrl, keyboardType: TextInputType.number,
              style: AppTextStyles.inputText,
              decoration: const InputDecoration(hintText: 'e.g. 28')),
          const SizedBox(height: 18),
          Text('Sex', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          _buildSexDropdown(),
          const SizedBox(height: 18),
          Text('Ethnicity', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          _buildEthnicityDropdown(),
          const SizedBox(height: 18),
          Text('Phone Number', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          TextField(controller: _phoneCtrl, keyboardType: TextInputType.phone,
              style: AppTextStyles.inputText,
              decoration: const InputDecoration(hintText: '+1 (555) 123-4567')),
          _buildErrorBanner(),
          const SizedBox(height: 28),
          _saving
              ? const Center(child: CircularProgressIndicator())
              : PrimaryButton(label: 'Continue', onPressed: _next),
        ]),
      );

  static const Map<String, String> _sexMap = {
    'Female': 'female',
    'Male':   'male',
  };

  Widget _buildSexDropdown() => Column(children: [
        GestureDetector(
          onTap: () => setState(() => _sexOpen = !_sexOpen),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.cardBorder)),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(_selectedSex != null
                      ? _sexMap.entries.firstWhere((e) => e.value == _selectedSex).key
                      : 'Select sex',
                  style: _selectedSex != null
                      ? AppTextStyles.inputText : AppTextStyles.inputHint),
              Icon(Icons.keyboard_arrow_down, color: AppColors.textMedium),
            ]),
          ),
        ),
        if (_sexOpen)
          Container(
            margin: const EdgeInsets.only(top: 4),
            decoration: BoxDecoration(color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.cardBorder),
                boxShadow: [BoxShadow(
                    color: Colors.black.withOpacity(0.06),
                    blurRadius: 12, offset: const Offset(0, 4))]),
            child: Column(children: _sexMap.keys.map((label) {
              final apiVal = _sexMap[label]!;
              final selected = _selectedSex == apiVal;
              return GestureDetector(
                onTap: () => setState(() {
                  _selectedSex = apiVal; _sexOpen = false;
                }),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                      color: selected ? AppColors.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(11)),
                  child: Text(label, style: TextStyle(fontSize: 14,
                      color: selected ? Colors.white : AppColors.textDark)),
                ),
              );
            }).toList()),
          ),
      ]);

  Widget _buildEthnicityDropdown() => Column(children: [
        GestureDetector(
          onTap: () => setState(() => _ethnicityOpen = !_ethnicityOpen),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.cardBorder)),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(_selectedEthnicity ?? 'Select ethnicity',
                  style: _selectedEthnicity != null
                      ? AppTextStyles.inputText : AppTextStyles.inputHint),
              Icon(Icons.keyboard_arrow_down, color: AppColors.textMedium),
            ]),
          ),
        ),
        if (_ethnicityOpen)
          Container(
            margin: const EdgeInsets.only(top: 4),
            decoration: BoxDecoration(color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.cardBorder),
                boxShadow: [BoxShadow(
                    color: Colors.black.withOpacity(0.06),
                    blurRadius: 12, offset: const Offset(0, 4))]),
            child: Column(children: _ethnicityMap.keys.map((label) {
              final selected = label == _selectedEthnicity;
              return GestureDetector(
                onTap: () => setState(() {
                  _selectedEthnicity = label; _ethnicityOpen = false;
                }),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                      color: selected ? AppColors.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(11)),
                  child: Text(label, style: TextStyle(fontSize: 14,
                      color: selected ? Colors.white : AppColors.textDark)),
                ),
              );
            }).toList()),
          ),
      ]);

  Widget _buildPhysicalMeasurements() {
    final h = double.tryParse(_heightCtrl.text);
    final w = double.tryParse(_weightCtrl.text);
    final previewBmi = (h != null && h > 0 && w != null && w > 0)
        ? w / ((h / 100) * (h / 100)) : null;
    final displayBmi = _serverBmi ?? previewBmi;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _buildStepHeader(icon: Icons.straighten,
          title: 'Physical Measurements', subtitle: 'Height, weight & BMI'),
      const SizedBox(height: 24),
      Text('Height (cm)', style: AppTextStyles.inputLabel),
      const SizedBox(height: 8),
      TextField(controller: _heightCtrl, keyboardType: TextInputType.number,
          style: AppTextStyles.inputText,
          decoration: const InputDecoration(hintText: 'e.g. 165'),
          onChanged: (_) => setState(() => _serverBmi = null)),
      const SizedBox(height: 18),
      Text('Weight (kg)', style: AppTextStyles.inputLabel),
      const SizedBox(height: 8),
      TextField(controller: _weightCtrl, keyboardType: TextInputType.number,
          style: AppTextStyles.inputText,
          decoration: const InputDecoration(hintText: 'e.g. 65'),
          onChanged: (_) => setState(() => _serverBmi = null)),
      if (displayBmi != null) ...[
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(color: const Color(0xFFEFF7F5),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.primary.withOpacity(0.2))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_serverBmi != null ? 'BMI (from server)' : 'BMI Preview',
                style: AppTextStyles.cardSubtitle
                    .copyWith(color: AppColors.textMedium, fontSize: 13)),
            const SizedBox(height: 4),
            Text(displayBmi.toStringAsFixed(1),
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700,
                    color: _bmiColor(displayBmi))),
          ]),
        ),
      ],
      _buildErrorBanner(),
      const SizedBox(height: 28),
      _buildNavButtons(),
    ]);
  }

  Color _bmiColor(double bmi) {
    if (bmi < 18.5) return const Color(0xFF3A7BD5);
    if (bmi < 25)   return AppColors.riskLow;
    if (bmi < 30)   return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  Widget _buildSkinChanges() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader(icon: Icons.face_retouching_natural_outlined,
              title: 'Skin Changes', subtitle: 'Acanthosis Nigricans screening'),
          const SizedBox(height: 16),
          Text('Acanthosis Nigricans is a darkening and thickening of the skin, '
              'often in the neck, armpits, or groin. It can be associated with insulin resistance.',
              style: AppTextStyles.screenSubtitle),
          const SizedBox(height: 24),
          Row(children: [
            _buildYesNoCard('Yes', _skinChanges == true,
                () => setState(() => _skinChanges = true)),
            const SizedBox(width: 12),
            _buildYesNoCard('No', _skinChanges == false,
                () => setState(() => _skinChanges = false)),
          ]),
          _buildErrorBanner(),
          const SizedBox(height: 24),
          _buildNavButtons(),
        ],
      );

  Widget _buildYesNoCard(String label, bool selected, VoidCallback onTap) =>
      Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(vertical: 24),
            decoration: BoxDecoration(
                color: selected
                    ? AppColors.primary.withOpacity(0.08) : AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: selected ? AppColors.primary : AppColors.cardBorder,
                    width: selected ? 1.5 : 1)),
            child: Center(
              child: Text(label, style: TextStyle(fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: selected ? AppColors.primary : AppColors.textDark)),
            ),
          ),
        ),
      );

  Widget _buildMenstrualHistory() => SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _buildStepHeader(icon: Icons.calendar_today_outlined,
              title: 'Menstrual History', subtitle: 'Cycle patterns & regularity'),
          const SizedBox(height: 24),
          Text('Typical cycle length (days)', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          TextField(controller: _cycleLengthCtrl,
              keyboardType: TextInputType.number, style: AppTextStyles.inputText,
              decoration: const InputDecoration(hintText: 'e.g. 28')),
          const SizedBox(height: 18),
          Text('Periods per year (approx.)', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          TextField(controller: _periodsPerYearCtrl,
              keyboardType: TextInputType.number, style: AppTextStyles.inputText,
              decoration: const InputDecoration(hintText: 'e.g. 12')),
          const SizedBox(height: 20),
          Text('Cycle regularity', style: AppTextStyles.inputLabel),
          const SizedBox(height: 12),
          Row(children: [
            _buildRegularityCard('Regular',   'regular'),
            const SizedBox(width: 12),
            _buildRegularityCard('Irregular', 'irregular'),
          ]),
          _buildErrorBanner(),
          const SizedBox(height: 28),
          _buildNavButtons(),
        ]),
      );

  Widget _buildRegularityCard(String label, String value) {
    final selected = _cycleRegularity == value;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _cycleRegularity = value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 22),
          decoration: BoxDecoration(
              color: selected
                  ? AppColors.primary.withOpacity(0.08) : AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: selected ? AppColors.primary : AppColors.cardBorder,
                  width: selected ? 1.5 : 1)),
          child: Center(
            child: Text(label, style: TextStyle(fontSize: 16,
                fontWeight: FontWeight.w600,
                color: selected ? AppColors.primary : AppColors.textDark)),
          ),
        ),
      ),
    );
  }

  Widget _buildWearableSetup() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader(icon: Icons.watch_outlined,
              title: 'Wearable Setup', subtitle: 'Connect your device (optional)'),
          const SizedBox(height: 16),
          Text('Connect a wearable for automatic HRV and activity data, '
              'or skip this step.', style: AppTextStyles.screenSubtitle),
          const SizedBox(height: 20),
          ..._wearables.map((w) {
            final selected = _selectedWearable == w['value'];
            return GestureDetector(
              onTap: () => setState(() => _selectedWearable = w['value'] as String),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                decoration: BoxDecoration(
                    color: AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: selected ? AppColors.primary : AppColors.cardBorder,
                        width: selected ? 1.5 : 1)),
                child: Row(children: [
                  Icon(w['icon'] as IconData,
                      color: AppColors.textMedium, size: 24),
                  const SizedBox(width: 14),
                  Text(w['label'] as String, style: AppTextStyles.inputText),
                ]),
              ),
            );
          }),
          _buildErrorBanner(),
          const SizedBox(height: 24),
          _buildNavButtons(showSkip: _selectedWearable == null),
        ],
      );

  Widget _buildPhcRegistration() => SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _buildStepHeader(icon: Icons.local_hospital_outlined,
              title: 'Your Health Centre', subtitle: 'Optional — helps route your care'),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.primary.withOpacity(0.05),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.primary.withOpacity(0.15))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline, size: 16, color: AppColors.primary),
              SizedBox(width: 8),
              Expanded(child: Text(
                'Select your nearest Primary Health Centre so the system '
                'knows where to route your care if your risk stays Low or Moderate.',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium, height: 1.5),
              )),
            ]),
          ),
          const SizedBox(height: 24),
          Text('State', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          _stateDropdown(onChanged: _clearPhcResults),
          const SizedBox(height: 16),
          Text('LGA (optional)', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          _lgaDropdown(onChanged: _clearPhcResults),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _loadingPhc ? null : _fetchPhcs,
              icon: _loadingPhc
                  ? const SizedBox(width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.search, size: 18),
              label: Text(_loadingPhc ? 'Searching…' : 'Search for Health Centres'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                side: const BorderSide(color: AppColors.primary),
                foregroundColor: AppColors.primary,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          if (_phcError != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: AppColors.riskHigh.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.riskHigh.withOpacity(0.2))),
              child: Row(children: [
                const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
                const SizedBox(width: 8),
                Expanded(child: Text(_phcError!,
                    style: const TextStyle(fontSize: 13, color: AppColors.riskHigh))),
              ]),
            ),
          ],
          if (_phcList.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Select your nearest health centre', style: AppTextStyles.inputLabel),
            const SizedBox(height: 8),
            ..._phcList.map((phc) {
              final id       = phc['id']   as String? ?? '';
              final name     = phc['name'] as String? ?? 'Unknown';
              final code     = phc['code'] as String? ?? '';
              final lga      = phc['lga']  as String? ?? '';
              final selected = _selectedPhcId == id;
              return GestureDetector(
                onTap: () => setState(() {
                  _selectedPhcId = id; _selectedPhcName = name;
                }),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                      color: selected
                          ? AppColors.primary.withOpacity(0.06) : AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: selected ? AppColors.primary : AppColors.cardBorder,
                          width: selected ? 1.5 : 1)),
                  child: Row(children: [
                    Container(
                      width: 36, height: 36,
                      decoration: BoxDecoration(
                          color: selected
                              ? AppColors.primary
                              : AppColors.primary.withOpacity(0.1),
                          shape: BoxShape.circle),
                      child: Icon(Icons.local_hospital, size: 18,
                          color: selected ? Colors.white : AppColors.primary),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(name, style: TextStyle(fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: selected ? AppColors.primary : AppColors.textDark)),
                      if (lga.isNotEmpty || code.isNotEmpty)
                        Text([if (lga.isNotEmpty) lga,
                              if (code.isNotEmpty) code].join('  •  '),
                            style: TextStyle(
                                fontSize: 12, color: AppColors.textMedium)),
                    ])),
                    if (selected)
                      const Icon(Icons.check_circle,
                          color: AppColors.primary, size: 20),
                  ]),
                ),
              );
            }),
          ],
          if (_selectedPhcId != null && _selectedPhcName != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: AppColors.riskLow.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.riskLow.withOpacity(0.25))),
              child: Row(children: [
                const Icon(Icons.check_circle_outline, size: 16, color: AppColors.riskLow),
                const SizedBox(width: 8),
                Expanded(child: Text('Selected: $_selectedPhcName',
                    style: const TextStyle(fontSize: 13, color: AppColors.riskLow,
                        fontWeight: FontWeight.w500))),
              ]),
            ),
          ],
          if (_phcBlockedMsg != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: AppColors.warningAmber.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.warningAmber.withOpacity(0.3))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.warning_amber_outlined,
                    size: 18, color: AppColors.warningAmber),
                const SizedBox(width: 10),
                Expanded(child: Text(_phcBlockedMsg!,
                    style: const TextStyle(fontSize: 13,
                        color: AppColors.warningAmber, height: 1.5))),
              ]),
            ),
          ],
          _buildErrorBanner(),
          const SizedBox(height: 28),
          _buildNavButtons(showSkip: true),
          const SizedBox(height: 8),
          Center(child: Text(
            'You can set or change your health centre any time\nfrom your profile settings.',
            style: AppTextStyles.smallText, textAlign: TextAlign.center,
          )),
          const SizedBox(height: 16),
        ]),
      );

  // ── Step 7 (direct patients): emergency hospital picker ────────────────────

  Widget _buildHospitalPicker() => SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _buildStepHeader(icon: Icons.local_hospital_outlined,
              title: 'Emergency Hospitals',
              subtitle: 'Pick up to 3 — used if your risk becomes critical'),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.warningAmber.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: AppColors.warningAmber.withOpacity(0.3))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.warning_amber_outlined, size: 16,
                  color: AppColors.warningAmber),
              const SizedBox(width: 8),
              Expanded(child: Text(
                'In a life-threatening emergency, call 112 or go to the '
                'nearest hospital. These picks help us route you quickly '
                'if your risk becomes critical.',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium,
                    height: 1.5),
              )),
            ]),
          ),
          const SizedBox(height: 20),

          // Location filters
          Text('State', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          _stateDropdown(onChanged: _onHospitalLocationChanged),
          const SizedBox(height: 16),
          Text('LGA (optional)', style: AppTextStyles.inputLabel),
          const SizedBox(height: 8),
          _lgaDropdown(onChanged: _onHospitalLocationChanged),
          const SizedBox(height: 16),

          // Search
          TextField(
            controller: _hospitalSearchCtrl,
            style: AppTextStyles.inputText,
            onChanged: _onHospitalSearchChanged,
            decoration: InputDecoration(
              hintText: 'Search hospital name…',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _hospitalSearchCtrl.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        _hospitalSearchCtrl.clear();
                        _onHospitalSearchChanged('');
                        setState(() {});
                      }),
            ),
          ),
          const SizedBox(height: 8),
          Text('${_selectedHospitals.length}/3 selected',
              style: AppTextStyles.smallText),

          // Selected chips
          if (_selectedHospitals.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final h in _selectedHospitals)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                      color: AppColors.primary.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: AppColors.primary.withOpacity(0.3))),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                      child: Text(h['name']?.toString() ?? '',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.primary)),
                    ),
                    const SizedBox(width: 4),
                    GestureDetector(
                      onTap: () =>
                          setState(() => _selectedHospitals.remove(h)),
                      child: const Icon(Icons.close, size: 14,
                          color: AppColors.primary),
                    ),
                  ]),
                ),
            ]),
          ],
          const SizedBox(height: 16),

          // Results
          if (_loadingHospitals)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_hospitalsError != null)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: AppColors.riskHigh.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: AppColors.riskHigh.withOpacity(0.2))),
              child: Row(children: [
                const Icon(Icons.error_outline, size: 16,
                    color: AppColors.riskHigh),
                const SizedBox(width: 8),
                Expanded(child: Text(_hospitalsError!,
                    style: const TextStyle(fontSize: 13,
                        color: AppColors.riskHigh))),
                TextButton(
                    onPressed: _fetchHospitals,
                    child: const Text('Retry')),
              ]),
            )
          else if (_hospitals.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text(
                _stateCtrl.text.trim().isEmpty
                    ? 'Select a state to browse hospitals.'
                    : 'No hospitals found. Try a different state, LGA or search.',
                style: AppTextStyles.smallText,
                textAlign: TextAlign.center,
              )),
            )
          else
            ..._hospitals.map(_hospitalCard),

          if (!_loadingHospitals &&
              _hospitals.length < _hospitalsTotal) ...[
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                onPressed: () async {
                  // Page through by loading the next page and appending.
                  final nextPage =
                      (_hospitals.length ~/ 30) + 1;
                  final res = await ApiService.listDirectHospitals(
                    stateName: _stateCtrl.text.trim(),
                    lgaName: _lgaCtrl.text.trim(),
                    search: _hospitalSearchCtrl.text.trim(),
                    page: nextPage,
                    pageSize: 30,
                  );
                  if (!mounted) return;
                  setState(() {
                    final seen =
                        _hospitals.map((h) => h['id']).toSet();
                    _hospitals.addAll((res['results'] as List)
                        .map((e) =>
                            Map<String, dynamic>.from(e as Map))
                        .where((h) => !seen.contains(h['id'])));
                    _hospitalsTotal =
                        (res['count'] as num?)?.toInt() ??
                            _hospitalsTotal;
                  });
                },
                child: const Text('Load more'),
              ),
            ),
          ],

          _buildErrorBanner(),
          const SizedBox(height: 28),
          _buildNavButtons(),
          const SizedBox(height: 16),
        ]),
      );

  Widget _hospitalCard(Map<String, dynamic> h) {
    final selected = _isHospitalSelected(h);
    final name = h['name']?.toString() ?? 'Unknown';
    final level = h['level']?.toString() ?? '';
    final ownership = h['ownership']?.toString() ?? '';
    final lga = h['lga_name']?.toString() ?? '';
    final stateName = h['state_name']?.toString() ?? '';
    final hasEmergency = h['has_emergency'] == true;
    final is24h = h['is_24h'] == true;
    final full = _selectedHospitals.length >= 3 && !selected;

    return GestureDetector(
      onTap: full ? null : () => _toggleHospital(h),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: selected
                ? AppColors.primary.withOpacity(0.06)
                : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: selected ? AppColors.primary : AppColors.cardBorder,
                width: selected ? 1.5 : 1)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 22, height: 22,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? AppColors.primary : Colors.transparent,
                border: Border.all(
                    color: selected
                        ? AppColors.primary
                        : AppColors.cardBorder,
                    width: 1.5)),
            child: selected
                ? const Icon(Icons.check, size: 14, color: Colors.white)
                : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              Text(name,
                  style: AppTextStyles.smallText.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textDark)),
              if (lga.isNotEmpty || stateName.isNotEmpty)
                Text('$lga${lga.isNotEmpty && stateName.isNotEmpty ? ', ' : ''}$stateName',
                    style: AppTextStyles.smallText.copyWith(
                        fontSize: 11, color: AppColors.textLight)),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 4, children: [
                if (level.isNotEmpty)
                  _hospitalTag(level),
                if (ownership.isNotEmpty)
                  _hospitalTag(ownership),
                if (hasEmergency)
                  _hospitalTag('Emergency',
                      color: AppColors.riskLow),
                if (is24h)
                  _hospitalTag('24h', color: AppColors.primary),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _hospitalTag(String label, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
            color: (color ?? AppColors.textLight).withOpacity(0.12),
            borderRadius: BorderRadius.circular(8)),
        child: Text(label,
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: color ?? AppColors.textMedium)),
      );
}

// ── Shared widgets ─────────────────────────────────────────────────────────────

class _PrepChip extends StatelessWidget {
  final IconData icon; final String label;
  const _PrepChip({required this.icon, required this.label});
  @override
  Widget build(BuildContext context) => Column(children: [
        Container(width: 36, height: 36,
            decoration: BoxDecoration(
                color: AppColors.primary.withOpacity(0.08), shape: BoxShape.circle),
            child: Icon(icon, size: 18, color: AppColors.primary)),
        const SizedBox(height: 4),
        Text(label, style: TextStyle(fontSize: 10, color: AppColors.textMedium)),
      ]);
}

class _LiveMetric extends StatelessWidget {
  final String label, value; final Color? color;
  const _LiveMetric({required this.label, required this.value, this.color});
  @override
  Widget build(BuildContext context) => Expanded(child: Column(children: [
        Text(value, style: TextStyle(fontSize: 13,
            fontWeight: FontWeight.w700, color: color ?? AppColors.textDark)),
        Text(label, style: TextStyle(fontSize: 9, color: AppColors.textMedium)),
      ]));
}

class _MetricPill extends StatelessWidget {
  final String label, value; final Color color;
  const _MetricPill({required this.label, required this.value, required this.color});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withOpacity(0.4))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: TextStyle(fontSize: 11, color: AppColors.textMedium)),
          const SizedBox(width: 4),
          Text(value, style: TextStyle(fontSize: 12,
              fontWeight: FontWeight.w700, color: color)),
        ]),
      );
}

class _HrvBox extends StatelessWidget {
  final String label, value, unit, normal; final bool isGood;
  const _HrvBox({required this.label, required this.value, required this.unit,
      required this.normal, required this.isGood});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: (isGood ? AppColors.riskLow : AppColors.warningAmber).withOpacity(0.07),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: (isGood ? AppColors.riskLow : AppColors.warningAmber)
                    .withOpacity(0.25))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 11,
              color: AppColors.textMedium, fontWeight: FontWeight.w500)),
          const SizedBox(height: 4),
          RichText(text: TextSpan(children: [
            TextSpan(text: value, style: TextStyle(fontSize: 20,
                fontWeight: FontWeight.w800,
                color: isGood ? AppColors.riskLow : AppColors.warningAmber)),
            TextSpan(text: ' $unit',
                style: TextStyle(fontSize: 11, color: AppColors.textMedium)),
          ])),
          const SizedBox(height: 3),
          Text(normal, style: TextStyle(fontSize: 10, color: AppColors.textLight)),
        ]),
      );
}

class _FaceFramePainter extends CustomPainter {
  final Color color;
  const _FaceFramePainter({required this.color});
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color..style = PaintingStyle.stroke
        ..strokeWidth = 3..strokeCap = StrokeCap.round;
    final cx = size.width / 2, cy = size.height / 2;
    final rw = size.width * 0.32, rh = size.height * 0.38;
    final cl = rw * 0.18;
    final r  = Rect.fromCenter(center: Offset(cx, cy), width: rw * 2, height: rh * 2);
    void corner(double x, double y, double dx, double dy) {
      canvas.drawLine(Offset(x, y), Offset(x + dx * cl, y), p);
      canvas.drawLine(Offset(x, y), Offset(x, y + dy * cl), p);
    }
    corner(r.left, r.top, 1, 1); corner(r.right, r.top, -1, 1);
    corner(r.left, r.bottom, 1, -1); corner(r.right, r.bottom, -1, -1);
  }
  @override
  bool shouldRepaint(_FaceFramePainter old) => old.color != color;
}
