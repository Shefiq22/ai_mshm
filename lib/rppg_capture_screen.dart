import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'api_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// RppgCaptureScreen
//
// Phase flow (camera opens immediately on screen load):
//   ready      → camera open, face frame shown, "Start Capture" button visible
//   countdown  → 3 … 2 … 1 animated on top of live camera
//   capturing  → live metrics + progress bar
//   processing → DSP
//   results    → Save / Retake / Use anyway
//   error      → camera permission failure
// ─────────────────────────────────────────────────────────────────────────────
class RppgCaptureScreen extends StatefulWidget {
  final bool isOnboarding;
  final Function(Map<String, dynamic>)? onCaptureComplete;
  final VoidCallback? onSkip;

  const RppgCaptureScreen({
    super.key,
    this.isOnboarding = true,
    this.onCaptureComplete,
    this.onSkip,
  });

  @override
  State<RppgCaptureScreen> createState() => _RppgCaptureScreenState();
}

class _RppgCaptureScreenState extends State<RppgCaptureScreen>
    with TickerProviderStateMixin {

  // ── camera ────────────────────────────────────────────────────────────────
  CameraController? _cameraController;
  bool _cameraReady = false;

  // ── phase: ready | countdown | capturing | processing | results | error ───
  String _phase = 'ready';

  // ── signal buffers ────────────────────────────────────────────────────────
  final List<double> _greenSignal     = [];
  final List<double> _redSignal       = [];
  final List<int>    _frameTimestamps = [];

  int  _facePresentFrames = 0;
  bool get _faceDetected  => _facePresentFrames > 10;

  // ── countdown ─────────────────────────────────────────────────────────────
  int    _countdown      = 3;
  Timer? _countdownTimer;

  // ── capture ───────────────────────────────────────────────────────────────
  Timer? _captureTimer;
  int    _captureSeconds = 0;
  int    get _targetSeconds => widget.isOnboarding ? 120 : 60;

  double _signalQualityPct = 0;
  int    _signalFrameCount = 0;

  // ── results ───────────────────────────────────────────────────────────────
  double _rmssd     = 0;
  double _sdnn      = 0;
  double _lfHf      = 0;
  double _heartRate = 0;
  double _asi       = 0;
  double _meanTemp  = 36.5;
  double _meanEda   = 2.0;
  String _quality   = 'poor';

  int     _retakeCount  = 0;
  static const int _maxRetakes = 2;

  bool    _submitting  = false;
  bool    _submitted   = false;
  String? _submitError;

  // ── animations ────────────────────────────────────────────────────────────
  late AnimationController _pulseController;
  late Animation<double>   _pulseAnim;

  // countdown scale animation
  late AnimationController _countdownAnim;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 900));
    _pulseAnim = Tween<double>(begin: 1.0, end: 1.18).animate(
        CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut));
    _pulseController.repeat(reverse: true);

    _countdownAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));

    // camera opens automatically
    _initCamera();
  }

  @override
  void dispose() {
    _captureTimer?.cancel();
    _countdownTimer?.cancel();
    _cameraController?.stopImageStream();
    _cameraController?.dispose();
    _pulseController.dispose();
    _countdownAnim.dispose();
    super.dispose();
  }

  // ── camera ────────────────────────────────────────────────────────────────

  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw Exception('No cameras found');
      final front = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );
      _cameraController = CameraController(
        front, ResolutionPreset.medium,
        enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await _cameraController!.initialize();
      if (!mounted) return;
      setState(() => _cameraReady = true);
      _cameraController!.startImageStream(_onFrame);
    } catch (_) {
      if (mounted) setState(() => _phase = 'error');
    }
  }

  // ── frame processing ──────────────────────────────────────────────────────

  void _onFrame(CameraImage image) {
    if (!mounted) return;
    try {
      final yPlane = image.planes[0];
      final uPlane = image.planes.length > 1 ? image.planes[1] : null;
      final vPlane = image.planes.length > 2 ? image.planes[2] : null;
      double sumGreen = 0, sumRed = 0;
      int count = 0;
      const step = 8;
      for (int row = 0; row < image.height; row += step) {
        for (int col = 0; col < image.width; col += step) {
          final yIdx = row * yPlane.bytesPerRow + col;
          if (yIdx >= yPlane.bytes.length) continue;
          final y = yPlane.bytes[yIdx].toDouble();
          double u = 128, v = 128;
          if (uPlane != null && vPlane != null) {
            final uvIdx = (row ~/ 2) * uPlane.bytesPerRow + (col ~/ 2);
            if (uvIdx < uPlane.bytes.length) {
              u = uPlane.bytes[uvIdx].toDouble();
              v = vPlane.bytes[uvIdx].toDouble();
            }
          }
          sumGreen += (y - 0.344 * (u - 128) - 0.714 * (v - 128)).clamp(0, 255);
          sumRed   += (y + 1.402 * (v - 128)).clamp(0, 255);
          count++;
        }
      }
      if (count == 0) return;
      final meanGreen = sumGreen / count;
      final meanRed   = sumRed   / count;

      if (meanGreen > 70 && meanGreen < 190) {
        _facePresentFrames = (_facePresentFrames + 1).clamp(0, 60);
      } else {
        _facePresentFrames = (_facePresentFrames - 2).clamp(0, 60);
      }

      if (_phase == 'capturing') {
        _greenSignal.add(meanGreen);
        _redSignal.add(meanRed);
        _frameTimestamps.add(DateTime.now().millisecondsSinceEpoch);
        _signalFrameCount++;
        if (_signalFrameCount % 30 == 0 && mounted) {
          setState(() => _signalQualityPct = _estimateSignalQuality());
        }
      }

      // update face detection indicator in ready phase
      if (_phase == 'ready' && mounted) {
        setState(() {}); // rebuild to refresh face frame colour
      }
    } catch (_) {}
  }

  // ── capture flow ──────────────────────────────────────────────────────────

  /// Called when user taps the "Start Capture" button
  void _onStartPressed() {
    if (_phase != 'ready') return;
    setState(() { _phase = 'countdown'; _countdown = 3; });
    _countdownAnim.forward(from: 0);
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      if (_countdown <= 1) {
        t.cancel();
        _beginCapture();
      } else {
        setState(() => _countdown--);
        _countdownAnim.forward(from: 0);
      }
    });
  }

  void _beginCapture() {
    _greenSignal.clear();
    _redSignal.clear();
    _frameTimestamps.clear();
    _signalFrameCount = 0;
    _signalQualityPct = 0;
    setState(() { _phase = 'capturing'; _captureSeconds = 0; });
    _captureTimer?.cancel();
    _captureTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      setState(() => _captureSeconds++);
      if (_captureSeconds >= _targetSeconds) { t.cancel(); _stopCapture(); }
    });
  }

  void _stopCapture() {
    _captureTimer?.cancel();
    setState(() => _phase = 'processing');
    _processSignal();
  }

  void _processSignal() async {
    await Future.microtask(() {});
    try {
      if (_greenSignal.length < 60) {
        _rmssd = 0; _sdnn = 0; _lfHf = 1.5;
        _heartRate = 0; _asi = 1.0; _quality = 'poor';
        _meanTemp = _estimateSkinTemp();
        _meanEda  = _estimateEda();
        if (mounted) setState(() => _phase = 'results');
        return;
      }
      final fs       = _estimateFps();
      final filtered = _bandpassFilter(_greenSignal, fs);
      final norm     = _normalise(filtered);
      final peaks    = _detectPeaks(norm, fs);
      final rrMs     = _peaksToRrIntervals(peaks, fs);
      _rmssd     = _calcRmssd(rrMs);
      _sdnn      = _calcSdnn(rrMs);
      _lfHf      = _calcLfHf(rrMs, fs);
      _heartRate = _calcHeartRate(rrMs);
      _asi       = _calcAsi(_rmssd, _sdnn, _lfHf);
      _meanTemp  = _estimateSkinTemp();
      _meanEda   = _estimateEda();
      _quality   = _rmssd >= 15 ? 'good' : 'poor';
      debugPrint('>>> rPPG: RMSSD=${_rmssd.toStringAsFixed(1)} '
          'SDNN=${_sdnn.toStringAsFixed(1)} HR=${_heartRate.toStringAsFixed(0)} '
          'ASI=${_asi.toStringAsFixed(3)} quality=$_quality');
    } catch (e) {
      debugPrint('>>> rPPG processing error: $e');
      _quality = 'poor';
    }
    if (mounted) setState(() => _phase = 'results');
  }

  void _retake() {
    if (_retakeCount >= _maxRetakes) return;
    setState(() {
      _retakeCount++;
      _phase       = 'ready';
      _submitted   = false;
      _submitError = null;
    });
  }

  // ── API ───────────────────────────────────────────────────────────────────

  Future<void> _submitToApi() async {
    if (_submitting) return;
    setState(() { _submitting = true; _submitError = null; });
    try {
      await ApiService.logRppgSession(
        rmssd:          _rmssd,
        meanTemp:       _meanTemp,
        meanEda:        _meanEda,
        asi:            _asi,
        sessionType:    widget.isOnboarding ? 'baseline' : 'morning',
        sessionQuality: _quality,
      );
      if (!mounted) return;
      _triggerPredictions();
      setState(() { _submitted = true; _submitting = false; });
      widget.onCaptureComplete?.call({
        'RMSSD':                  _rmssd,
        'SDNN':                   _sdnn,
        'LF_HF':                  _lfHf,
        'heart_rate':             _heartRate,
        'Autonomic_Stress_Index': _asi,
        'session_quality':        _quality,
        'retake_count':           _retakeCount,
        'mean_temp':              _meanTemp,
        'mean_eda':               _meanEda,
      });
    } catch (_) {
      if (mounted) {
        setState(() {
        _submitError = 'Could not save session. Please try again.';
        _submitting  = false;
      });
      }
    }
  }

  void _triggerPredictions() async {
    try {
      await Future.wait([
        ApiService.predictRppgMetabolicCardio(),
        ApiService.predictRppgStressReproductive(),
        ApiService.predictRppgAnomaly(),
        ApiService.triggerComprehensivePrediction(),
      ]);
      debugPrint('>>> rPPG predictions + comprehensive triggered');
    } catch (e) {
      debugPrint('>>> prediction trigger (non-fatal): $e');
    }
  }

  // ── DSP helpers ───────────────────────────────────────────────────────────

  double _estimateFps() {
    if (_frameTimestamps.length < 2) return 30.0;
    final elapsed = _frameTimestamps.last - _frameTimestamps.first;
    return (_frameTimestamps.length - 1) / (elapsed / 1000.0);
  }

  List<double> _bandpassFilter(List<double> signal, double fs) {
    final dt = 1.0 / fs;
    final alphaHp = (1.0 / (2 * math.pi * 0.7)) /
        ((1.0 / (2 * math.pi * 0.7)) + dt);
    final hp = <double>[];
    double prev = signal[0], prevHp = 0;
    for (int i = 0; i < signal.length; i++) {
      final hpVal = alphaHp * (prevHp + signal[i] - prev);
      hp.add(hpVal); prev = signal[i]; prevHp = hpVal;
    }
    final alphaLp = dt / ((1.0 / (2 * math.pi * 4.0)) + dt);
    final lp = <double>[];
    double prevLp = hp[0];
    for (final v in hp) { prevLp += alphaLp * (v - prevLp); lp.add(prevLp); }
    return lp;
  }

  List<double> _normalise(List<double> s) {
    final mean     = s.reduce((a, b) => a + b) / s.length;
    final variance = s.map((v) => (v - mean) * (v - mean))
            .reduce((a, b) => a + b) / s.length;
    final std = math.sqrt(variance);
    if (std < 1e-6) return s.map((_) => 0.0).toList();
    return s.map((v) => (v - mean) / std).toList();
  }

  List<int> _detectPeaks(List<double> signal, double fs) {
    final minDist = (fs * 0.4).round();
    final peaks   = <int>[];
    for (int i = 1; i < signal.length - 1; i++) {
      if (signal[i] > signal[i - 1] && signal[i] > signal[i + 1]) {
        if (peaks.isEmpty || i - peaks.last >= minDist) {
          peaks.add(i);
        } else if (signal[i] > signal[peaks.last]) {
          peaks[peaks.length - 1] = i;
        }
      }
    }
    return peaks;
  }

  List<double> _peaksToRrIntervals(List<int> peaks, double fs) {
    final rr = <double>[];
    for (int i = 1; i < peaks.length; i++) {
      final ms = (peaks[i] - peaks[i - 1]) / fs * 1000.0;
      if (ms >= 300 && ms <= 2000) rr.add(ms);
    }
    return rr;
  }

  double _calcRmssd(List<double> rr) {
    if (rr.length < 2) return 0;
    double sumSq = 0;
    for (int i = 1; i < rr.length; i++) {
      final d = rr[i] - rr[i - 1]; sumSq += d * d;
    }
    return math.sqrt(sumSq / (rr.length - 1));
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

  double _variance(List<double> data) {
    if (data.isEmpty) return 0;
    final mean = data.reduce((a, b) => a + b) / data.length;
    return data.map((v) => (v - mean) * (v - mean))
            .reduce((a, b) => a + b) / data.length;
  }

  double _calcHeartRate(List<double> rr) {
    if (rr.isEmpty) return 0;
    return 60000.0 / (rr.reduce((a, b) => a + b) / rr.length);
  }

  double _calcAsi(double rmssd, double sdnn, double lfHf) {
    if (rmssd < 1) return 1.0;
    return ((50.0 / rmssd).clamp(0.1, 2.0) +
            (lfHf / 5.0).clamp(0.0, 0.5)).clamp(0.0, 1.58);
  }

  double _estimateSkinTemp() {
    if (_redSignal.isEmpty) return 36.5;
    final meanRed = _redSignal.reduce((a, b) => a + b) / _redSignal.length;
    return (35.5 + (meanRed - 90) / (200 - 90) * 2.5).clamp(35.0, 39.0);
  }

  double _estimateEda() {
    if (_greenSignal.length < 60) return 2.0;
    final n    = _greenSignal.length;
    final ws   = (n * 0.1).round().clamp(10, 60);
    final early = _greenSignal.sublist(0, ws);
    final late  = _greenSignal.sublist(n - ws);
    final drift = ((late.reduce((a, b) => a + b) / late.length) -
                   (early.reduce((a, b) => a + b) / early.length)).abs();
    return (0.5 + drift / 20.0 * 4.5).clamp(0.1, 10.0);
  }

  double _estimateLiveRmssd() {
    if (_greenSignal.length < 60) return 0;
    final recent = _greenSignal.length > 300
        ? _greenSignal.sublist(_greenSignal.length - 300) : _greenSignal;
    return _calcRmssd(_peaksToRrIntervals(
        _detectPeaks(_normalise(_bandpassFilter(recent, _estimateFps())),
            _estimateFps()),
        _estimateFps()));
  }

  double _estimateLiveHeartRate() {
    if (_greenSignal.length < 60) return 0;
    final recent = _greenSignal.length > 300
        ? _greenSignal.sublist(_greenSignal.length - 300) : _greenSignal;
    return _calcHeartRate(_peaksToRrIntervals(
        _detectPeaks(_normalise(_bandpassFilter(recent, _estimateFps())),
            _estimateFps()),
        _estimateFps()));
  }

  double _estimateSignalQuality() {
    if (_greenSignal.length < 30) return 0;
    final recent = _greenSignal.length > 90
        ? _greenSignal.sublist(_greenSignal.length - 90) : _greenSignal;
    final std = math.sqrt(_variance(recent));
    if (std < 0.5) return 0.2;
    if (std > 20)  return 0.3;
    return (std / 10.0).clamp(0.3, 1.0);
  }

  String _fmt(int seconds) {
    final m = seconds ~/ 60, s = seconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  // ── build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
          onPressed: () {
            _captureTimer?.cancel();
            _countdownTimer?.cancel();
            Navigator.pop(context);
          },
        ),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            widget.isOnboarding ? 'HRV Baseline (2 min)' : 'HRV Check-in (1 min)',
            style: const TextStyle(
                fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.textDark),
          ),
          Text(
            widget.isOnboarding
                ? 'Remote photoplethysmography baseline'
                : 'Daily heart rate variability',
            style: const TextStyle(fontSize: 11, color: AppColors.textMedium),
          ),
        ]),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    switch (_phase) {
      case 'ready':      return _buildReadyView();
      case 'countdown':  return _buildCountdownView();
      case 'capturing':  return _buildCapturingView();
      case 'processing': return _buildProcessingView();
      case 'results':    return _buildResultsView();
      case 'error':      return _buildErrorView();
      default:           return _buildReadyView();
    }
  }

  // ── ready: camera live + face frame + Start button ────────────────────────

  Widget _buildReadyView() {
    final qualityColor = _signalQualityPct > 0.6 ? AppColors.riskLow
        : _signalQualityPct > 0.3 ? AppColors.warningAmber : AppColors.riskHigh;

    return Column(children: [
      // camera + face overlay
      _buildCameraPreview(
        overlay: Stack(children: [
          // face frame corners
          CustomPaint(
            painter: _FaceFramePainter(
                color: _faceDetected ? AppColors.riskLow : Colors.white),
          ),
          // face status chip top-right
          Positioned(
            top: 12, right: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(20)),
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

      // bottom panel
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // prep info row
              Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                _PrepChip(icon: Icons.timer_outlined,
                    label: widget.isOnboarding ? '2 min' : '1 min'),
                const _PrepChip(icon: Icons.wb_sunny_outlined, label: 'Even light'),
                const _PrepChip(icon: Icons.straighten, label: '20–40 cm'),
                const _PrepChip(icon: Icons.do_not_touch_outlined, label: 'Stay still'),
              ]),

              const SizedBox(height: 4),

              // instruction card — changes colour when face detected
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                    color: (_faceDetected ? AppColors.riskLow : AppColors.warningAmber)
                        .withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: (_faceDetected
                                ? AppColors.riskLow
                                : AppColors.warningAmber)
                            .withOpacity(0.3))),
                child: Row(children: [
                  Icon(
                    _faceDetected ? Icons.check_circle_outline : Icons.info_outline,
                    color: _faceDetected ? AppColors.riskLow : AppColors.warningAmber,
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
                          color: _faceDetected
                              ? AppColors.riskLow
                              : AppColors.warningAmber,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ]),
              ),

              const SizedBox(height: 4),

              // START button — the primary CTA
              Column(children: [
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _cameraReady ? _onStartPressed : null,
                    icon: const Icon(Icons.play_circle_filled,
                        color: Colors.white, size: 22),
                    label: Text(
                      'Start ${widget.isOnboarding ? "2-Minute" : "1-Minute"} Capture',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor:
                          _cameraReady ? AppColors.primary : AppColors.textLight,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                    ),
                  ),
                ),
                if (!_cameraReady)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Opening camera…',
                        style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
                  ),
                if (!widget.isOnboarding && widget.onSkip != null) ...[
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: widget.onSkip,
                    child: const Text('Skip HRV check-in',
                        style: TextStyle(color: AppColors.textMedium)),
                  ),
                ],
              ]),
            ],
          ),
        ),
      ),
    ]);
  }

  // ── countdown: animated number on top of live camera ─────────────────────

  Widget _buildCountdownView() {
    return Column(children: [
      _buildCameraPreview(
        overlay: Container(
          color: Colors.black54,
          child: Center(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              // scale-animated countdown digit
              ScaleTransition(
                scale: Tween<double>(begin: 0.5, end: 1.0).animate(
                    CurvedAnimation(parent: _countdownAnim, curve: Curves.elasticOut)),
                child: Text(
                  '$_countdown',
                  style: const TextStyle(
                      fontSize: 128,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                      shadows: [Shadow(blurRadius: 20, color: Colors.black54)]),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.85),
                    borderRadius: BorderRadius.circular(20)),
                child: const Text(
                  'Stay still — capture starting…',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white),
                ),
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
            Text(
              'Capture begins in $_countdown…',
              style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.textDark),
            ),
            const SizedBox(height: 4),
            const Text('Keep your face in frame and remain still.',
                style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
          ]),
        ),
      ),
    ]);
  }

  // ── capturing ─────────────────────────────────────────────────────────────

  Widget _buildCapturingView() {
    final progress     = _captureSeconds / _targetSeconds;
    final qualityColor = _signalQualityPct > 0.6 ? AppColors.riskLow
        : _signalQualityPct > 0.3 ? AppColors.warningAmber : AppColors.riskHigh;
    final qualityLabel = _signalQualityPct > 0.6 ? 'Good'
        : _signalQualityPct > 0.3 ? 'Fair' : 'Poor';

    return Column(children: [
      _buildCameraPreview(
        overlay: Positioned(
          top: 12, left: 12, right: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
                color: Colors.black54, borderRadius: BorderRadius.circular(20)),
            child: Row(children: [
              // blinking record dot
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
                    style: TextStyle(
                        color: qualityColor, fontSize: 11, fontWeight: FontWeight.w600)),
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
                  Text(
                    '${_fmt(_captureSeconds)} / ${_fmt(_targetSeconds)}',
                    style: const TextStyle(
                        fontSize: 28, fontWeight: FontWeight.w800,
                        color: AppColors.textDark),
                  ),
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
                    value: progress,
                    minHeight: 10,
                    backgroundColor: AppColors.cardBorder,
                    valueColor:
                        const AlwaysStoppedAnimation<Color>(AppColors.primary),
                  ),
                ),
                const SizedBox(height: 16),
                // live metrics card
                if (_greenSignal.length > 60)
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
                              ? '~${_estimateLiveRmssd().toStringAsFixed(1)}ms'
                              : '…'),
                      _LiveMetric(
                          label: 'HR est.',
                          value: _captureSeconds > 10
                              ? '~${_estimateLiveHeartRate().toStringAsFixed(0)}bpm'
                              : '…'),
                      _LiveMetric(
                          label: 'Temp*',
                          value: '${_estimateSkinTemp().toStringAsFixed(1)}°C'),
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
                    _MetricPill(
                        label: 'Frames',
                        value: '${_signalFrameCount}f',
                        color: AppColors.primary),
                    const SizedBox(width: 8),
                    _MetricPill(
                        label: 'Time',
                        value: '${_captureSeconds}s',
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
                      style: TextStyle(
                          fontSize: 13,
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

  // ── processing ────────────────────────────────────────────────────────────

  Widget _buildProcessingView() => Center(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const CircularProgressIndicator(color: AppColors.primary),
          const SizedBox(height: 20),
          const Text('Analysing signal…',
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.textDark)),
          const SizedBox(height: 8),
          Text('Extracting HRV metrics from ${_greenSignal.length} frames',
              style: const TextStyle(fontSize: 13, color: AppColors.textMedium)),
        ]),
      );

  // ── results ───────────────────────────────────────────────────────────────

  Widget _buildResultsView() {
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
                    .withOpacity(0.3)),
          ),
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
                    ? 'Signal quality poor — RMSSD too low for reliable HRV'
                    : 'Signal quality good — HRV captured successfully',
                style: TextStyle(
                    fontSize: 13,
                    color: isPoor ? AppColors.warningAmber : AppColors.riskLow,
                    fontWeight: FontWeight.w600),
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
              Expanded(child: _HrvMetricBox(label: 'RMSSD',
                  value: _rmssd.toStringAsFixed(1), unit: 'ms',
                  normal: '20–50 ms', isGood: _rmssd >= 20)),
              const SizedBox(width: 10),
              Expanded(child: _HrvMetricBox(label: 'SDNN',
                  value: _sdnn.toStringAsFixed(1), unit: 'ms',
                  normal: '30–100 ms', isGood: _sdnn >= 30)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: _HrvMetricBox(label: 'Heart Rate',
                  value: _heartRate.toStringAsFixed(0), unit: 'bpm',
                  normal: '50–100 bpm',
                  isGood: _heartRate >= 50 && _heartRate <= 100)),
              const SizedBox(width: 10),
              Expanded(child: _HrvMetricBox(label: 'LF/HF',
                  value: _lfHf.toStringAsFixed(2), unit: 'ratio',
                  normal: '1–4 ratio', isGood: _lfHf >= 1 && _lfHf <= 4)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: _HrvMetricBox(label: 'Stress Index',
                  value: _asi.toStringAsFixed(3), unit: 'ASI',
                  normal: '< 0.5 low', isGood: _asi < 0.5)),
              const SizedBox(width: 10),
              Expanded(child: _HrvMetricBox(label: 'Skin Temp*',
                  value: _meanTemp.toStringAsFixed(1), unit: '°C',
                  normal: '35–38 °C',
                  isGood: _meanTemp >= 35 && _meanTemp <= 38)),
            ]),
            const SizedBox(height: 8),
            const Text(
              '* Temp & EDA are camera-derived estimates, not sensor readings.',
              style: TextStyle(fontSize: 10, color: AppColors.textLight,
                  fontStyle: FontStyle.italic),
              textAlign: TextAlign.center,
            ),
          ]),
        ),
        const SizedBox(height: 16),

        // submit error
        if (_submitError != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.riskHigh.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.riskHigh.withOpacity(0.3))),
            child: Row(children: [
              const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
              const SizedBox(width: 8),
              Expanded(child: Text(_submitError!,
                  style: const TextStyle(fontSize: 13, color: AppColors.riskHigh))),
            ]),
          ),
          const SizedBox(height: 12),
        ],

        if (!_submitted) ...[
          if (canRetake) ...[
            Text('Attempt ${_retakeCount + 1} of 3',
                style: const TextStyle(fontSize: 12, color: AppColors.textMedium)),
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
                      style: TextStyle(
                          color: AppColors.primary, fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: _submitting ? null : _submitToApi,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.warningAmber,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: _submitting
                      ? const SizedBox(width: 18, height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Use anyway',
                          style: TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w600)),
                ),
              ),
            ]),
          ] else ...[
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _submitting ? null : _submitToApi,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: _submitting
                    ? const SizedBox(width: 20, height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Save & Continue',
                        style: TextStyle(color: Colors.white,
                            fontSize: 15, fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ] else ...[
          // saved — return result
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: AppColors.riskLow.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.riskLow.withOpacity(0.3))),
            child: const Row(children: [
              Icon(Icons.check_circle, color: AppColors.riskLow, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text('Session saved successfully!',
                    style: TextStyle(fontSize: 14, color: AppColors.riskLow,
                        fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: () => Navigator.pop(context, {
                'RMSSD':                  _rmssd,
                'SDNN':                   _sdnn,
                'LF_HF':                  _lfHf,
                'heart_rate':             _heartRate,
                'Autonomic_Stress_Index': _asi,
                'session_quality':        _quality,
                'retake_count':           _retakeCount,
              }),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.riskLow,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              child: const Text('Continue →',
                  style: TextStyle(color: Colors.white,
                      fontSize: 15, fontWeight: FontWeight.w600)),
            ),
          ),
        ],
      ]),
    );
  }

  // ── error ─────────────────────────────────────────────────────────────────

  Widget _buildErrorView() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.no_photography_outlined,
                size: 56, color: AppColors.riskHigh),
            const SizedBox(height: 16),
            const Text('Camera unavailable',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700,
                    color: AppColors.textDark)),
            const SizedBox(height: 8),
            const Text(
              'Please allow camera access in your device settings, '
              'then restart the app.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: AppColors.textMedium),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _initCamera,
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
              child: const Text('Retry', style: TextStyle(color: Colors.white)),
            ),
            if (widget.onSkip != null) ...[
              const SizedBox(height: 12),
              TextButton(onPressed: widget.onSkip,
                  child: const Text('Skip',
                      style: TextStyle(color: AppColors.textMedium))),
            ],
          ]),
        ),
      );

  // ── camera preview ────────────────────────────────────────────────────────

  Widget _buildCameraPreview({required Widget overlay}) => AspectRatio(
        aspectRatio: 3 / 4,
        child: Stack(fit: StackFit.expand, children: [
          if (_cameraReady && _cameraController != null)
            CameraPreview(_cameraController!)
          else
            Container(
                color: Colors.black,
                child: const Center(
                    child: CircularProgressIndicator(color: Colors.white))),
          overlay,
        ]),
      );
}

// ─── Small prep chip ──────────────────────────────────────────────────────────

class _PrepChip extends StatelessWidget {
  final IconData icon;
  final String   label;
  const _PrepChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) => Column(children: [
        Container(
          width: 36, height: 36,
          decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.08),
              shape: BoxShape.circle),
          child: Icon(icon, size: 18, color: AppColors.primary),
        ),
        const SizedBox(height: 4),
        Text(label,
            style: const TextStyle(fontSize: 10, color: AppColors.textMedium)),
      ]);
}

// ─── Shared metric widgets ────────────────────────────────────────────────────

class _LiveMetric extends StatelessWidget {
  final String label, value;
  final Color  color;
  const _LiveMetric(
      {required this.label, required this.value, this.color = AppColors.textDark});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(children: [
          Text(value,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
          Text(label,
              style: const TextStyle(fontSize: 9, color: AppColors.textMedium)),
        ]),
      );
}

class _MetricPill extends StatelessWidget {
  final String label, value;
  final Color  color;
  const _MetricPill({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withOpacity(0.4))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textMedium)),
          const SizedBox(width: 4),
          Text(value, style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w700, color: color)),
        ]),
      );
}

class _HrvMetricBox extends StatelessWidget {
  final String label, value, unit, normal;
  final bool   isGood;
  const _HrvMetricBox({required this.label, required this.value,
      required this.unit, required this.normal, required this.isGood});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: (isGood ? AppColors.riskLow : AppColors.warningAmber)
                .withOpacity(0.07),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: (isGood ? AppColors.riskLow : AppColors.warningAmber)
                    .withOpacity(0.25))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: const TextStyle(fontSize: 11, color: AppColors.textMedium,
                  fontWeight: FontWeight.w500)),
          const SizedBox(height: 4),
          RichText(text: TextSpan(children: [
            TextSpan(
                text: value,
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800,
                    color: isGood ? AppColors.riskLow : AppColors.warningAmber)),
            TextSpan(text: ' $unit',
                style: const TextStyle(fontSize: 11, color: AppColors.textMedium)),
          ])),
          const SizedBox(height: 3),
          Text(normal,
              style: const TextStyle(fontSize: 10, color: AppColors.textLight)),
        ]),
      );
}

// ─── Painters ─────────────────────────────────────────────────────────────────

class _FaceFramePainter extends CustomPainter {
  final Color color;
  const _FaceFramePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color       = color
      ..style       = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap   = StrokeCap.round;
    final cx = size.width / 2, cy = size.height / 2;
    final rw = size.width * 0.32, rh = size.height * 0.38;
    final cl = rw * 0.18;
    final r  = Rect.fromCenter(center: Offset(cx, cy), width: rw * 2, height: rh * 2);

    void corner(double x, double y, double dx, double dy) {
      canvas.drawLine(Offset(x, y), Offset(x + dx * cl, y), paint);
      canvas.drawLine(Offset(x, y), Offset(x, y + dy * cl), paint);
    }
    corner(r.left,  r.top,    1,  1);
    corner(r.right, r.top,   -1,  1);
    corner(r.left,  r.bottom, 1, -1);
    corner(r.right, r.bottom,-1, -1);
  }

  @override
  bool shouldRepaint(_FaceFramePainter old) => old.color != color;
}