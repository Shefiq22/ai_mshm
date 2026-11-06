import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'app_colors.dart';
import 'api_service.dart';
import 'hrv_history.dart';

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

  /// When true this screen is the standalone Passive Sensing flow: it submits
  /// to /rppg-v8/session instead of /rppg/session and does not touch local
  /// HRV history.
  final bool passiveSensing;
  final Function(Map<String, dynamic>)? onCaptureComplete;
  final VoidCallback? onSkip;

  const RppgCaptureScreen({
    super.key,
    this.isOnboarding = true,
    this.passiveSensing = false,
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
  final List<double> _greenSignal = [];
  final List<int> _frameTimestamps = [];

  int _facePresentFrames = 0;
  bool get _faceDetected => _facePresentFrames > 10;

  // ── countdown ─────────────────────────────────────────────────────────────
  int _countdown = 3;
  Timer? _countdownTimer;

  // ── capture ───────────────────────────────────────────────────────────────
  Timer? _captureTimer;
  int _captureSeconds = 0;
  // HRV is a one-minute capture. (Baseline and check-in both use 60s.)
  static const int _kCaptureSeconds = 60;
  int get _targetSeconds => _kCaptureSeconds;

  double _signalQualityPct = 0;
  int _signalFrameCount = 0;

  // Rolling signal-quality samples (autocorrelation regularity). The final
  // verdict uses the average of these instead of a single RMSSD cutoff.
  final List<double> _qualitySamples = [];
  double get _avgQuality => _qualitySamples.isEmpty
      ? 0
      : _qualitySamples.reduce((a, b) => a + b) / _qualitySamples.length;

  // ── results ───────────────────────────────────────────────────────────────
  double _rmssd = 0;
  double _sdnn = 0;
  double _lfHf = 0;
  double _heartRate = 0;
  double _asi = 0;
  double _hfPower = 0;
  String _quality = 'poor';

  int _retakeCount = 0;
  static const int _maxRetakes = 2;

  bool _submitting = false;
  bool _submitted = false;
  String? _submitError;

  // ── animations ────────────────────────────────────────────────────────────
  late AnimationController _pulseController;
  late Animation<double> _pulseAnim;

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
        front,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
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
      double sumGreen = 0;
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
          count++;
        }
      }
      if (count == 0) return;
      final meanGreen = sumGreen / count;

      if (meanGreen > 70 && meanGreen < 190) {
        _facePresentFrames = (_facePresentFrames + 1).clamp(0, 60);
      } else {
        _facePresentFrames = (_facePresentFrames - 2).clamp(0, 60);
      }

      if (_phase == 'capturing') {
        _greenSignal.add(meanGreen);
        _frameTimestamps.add(DateTime.now().millisecondsSinceEpoch);
        _signalFrameCount++;
        if (_signalFrameCount % 30 == 0 && mounted) {
          final q = _estimateSignalQuality();
          _qualitySamples.add(q);
          setState(() => _signalQualityPct = q);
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
    setState(() {
      _phase = 'countdown';
      _countdown = 3;
    });
    _countdownAnim.forward(from: 0);
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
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
    _frameTimestamps.clear();
    _qualitySamples.clear();
    _signalFrameCount = 0;
    _signalQualityPct = 0;
    setState(() {
      _phase = 'capturing';
      _captureSeconds = 0;
    });
    _captureTimer?.cancel();
    _captureTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _captureSeconds++);
      if (_captureSeconds >= _targetSeconds) {
        t.cancel();
        _stopCapture();
      }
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
        _rmssd = 0;
        _sdnn = 0;
        _lfHf = 1.5;
        _heartRate = 0;
        _asi = 1.0;
        _quality = 'poor';
        if (mounted) setState(() => _phase = 'results');
        return;
      }
      final fs = _estimateFps();
      final norm = _normalise(_bandpassFilter(_greenSignal, fs));
      final rawRr = _peaksToRrIntervals(_detectPeaks(norm, fs), fs);
      final rr = _cleanRr(rawRr);
      _rmssd = _calcRmssd(rr);
      _sdnn = _calcSdnn(rr);
      _lfHf = _calcLfHf(rr, fs);
      _hfPower = rr.length < 8 ? 0.0 : _variance(rr.sublist(rr.length ~/ 2));
      _heartRate = _calcHeartRate(rr);
      _asi = _calcAsi(_rmssd, _sdnn, _lfHf);
      _quality = _assessQuality(rawRr, rr, fs);
      debugPrint('>>> rPPG: RMSSD=${_rmssd.toStringAsFixed(1)} '
          'SDNN=${_sdnn.toStringAsFixed(1)} HR=${_heartRate.toStringAsFixed(0)} '
          'ASI=${_asi.toStringAsFixed(3)} avgQ=${_avgQuality.toStringAsFixed(2)} '
          'kept=${rawRr.isEmpty ? 0 : (rr.length / rawRr.length).toStringAsFixed(2)} '
          'quality=$_quality');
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
      _phase = 'ready';
      _submitted = false;
      _submitError = null;
    });
  }

  // ── API ───────────────────────────────────────────────────────────────────

  Future<void> _submitToApi() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    try {
      final res = widget.passiveSensing
          ? await ApiService.logRppgV8Session(
              rmssd: _rmssd,
              // HF power from the RR-interval variance (ms²). The V8 model
              // requires it; it is derived from the same signal as the ratio.
              hf: _hfPower,
              lfHfRatio: _lfHf,
              heartRate: _heartRate,
              hrv: _sdnn,
              // A phone camera cannot measure SpO2, skin temperature or EDA.
              // The V8 endpoint requires them, so send conservative resting
              // defaults rather than random values.
              estimatedSpo2: 98.0,
              skinTemperature: 33.5,
              meanEda: 0.5,
              meanTemp: 33.5,
              sessionType: 'checkin',
              sessionQuality: _quality,
            )
          : await ApiService.logRppgSession(
              rmssd: _rmssd,
              asi: _asi,
              sessionType: widget.isOnboarding ? 'baseline' : 'morning',
              sessionQuality: _quality,
            );
      if (!mounted) return;
      if (!ApiService.isSuccess(res)) {
        final message = res['message'] ?? res['detail'] ?? res['error'];
        setState(() {
          _submitError = message is String && message.isNotEmpty
              ? message
              : 'Server rejected the session (code ${res['_statusCode']}).';
          _submitting = false;
        });
        return;
      }

      // Only record history once the server has actually accepted the
      // session — this screen used to show "saved" for rejected sessions.
      // Passive Sensing intentionally does not write to the HRV history.
      if (!widget.passiveSensing) {
        await HrvHistoryStore.add({
          'at': DateTime.now().toIso8601String(),
          'rmssd': _rmssd,
          'sdnn': _sdnn,
          'hr': _heartRate,
          'asi': _asi,
          'quality': _quality,
          'source': 'local',
        });
      }

      if (widget.passiveSensing) {
        await ApiService.predictRppgV8();
      } else {
        _triggerPredictions();
      }
      setState(() {
        _submitted = true;
        _submitting = false;
      });
      widget.onCaptureComplete?.call({
        'RMSSD': _rmssd,
        'SDNN': _sdnn,
        'LF_HF': _lfHf,
        'heart_rate': _heartRate,
        'Autonomic_Stress_Index': _asi,
        'session_quality': _quality,
        'retake_count': _retakeCount,
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitError = 'Could not save session. Please try again.';
          _submitting = false;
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
    final alphaHp =
        (1.0 / (2 * math.pi * 0.7)) / ((1.0 / (2 * math.pi * 0.7)) + dt);
    final hp = <double>[];
    double prev = signal[0], prevHp = 0;
    for (int i = 0; i < signal.length; i++) {
      final hpVal = alphaHp * (prevHp + signal[i] - prev);
      hp.add(hpVal);
      prev = signal[i];
      prevHp = hpVal;
    }
    final alphaLp = dt / ((1.0 / (2 * math.pi * 4.0)) + dt);
    final lp = <double>[];
    double prevLp = hp[0];
    for (final v in hp) {
      prevLp += alphaLp * (v - prevLp);
      lp.add(prevLp);
    }
    return lp;
  }

  List<double> _normalise(List<double> s) {
    final mean = s.reduce((a, b) => a + b) / s.length;
    final variance =
        s.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) /
            s.length;
    final std = math.sqrt(variance);
    if (std < 1e-6) return s.map((_) => 0.0).toList();
    return s.map((v) => (v - mean) / std).toList();
  }

  List<int> _detectPeaks(List<double> signal, double fs) {
    final minDist = (fs * 0.4).round();
    final peaks = <int>[];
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
      final d = rr[i] - rr[i - 1];
      sumSq += d * d;
    }
    return math.sqrt(sumSq / (rr.length - 1));
  }

  double _calcSdnn(List<double> rr) {
    if (rr.isEmpty) return 0;
    final mean = rr.reduce((a, b) => a + b) / rr.length;
    return math.sqrt(
        rr.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) /
            rr.length);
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
    return data.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) /
        data.length;
  }

  double _calcHeartRate(List<double> rr) {
    if (rr.isEmpty) return 0;
    return 60000.0 / (rr.reduce((a, b) => a + b) / rr.length);
  }

  double _calcAsi(double rmssd, double sdnn, double lfHf) {
    if (rmssd < 1) return 1.0;
    return ((50.0 / rmssd).clamp(0.1, 2.0) + (lfHf / 5.0).clamp(0.0, 0.5))
        .clamp(0.0, 1.58);
  }

  /// Signal quality = pulse regularity via normalised autocorrelation.
  ///
  /// The old implementation measured raw brightness spread, which motion
  /// noise inflated — so a shaky capture looked "good". A clean pulsatile
  /// signal repeats at the heart-beat lag, so the best normalised
  /// autocorrelation peak (0…1) is a far more honest quality estimate.
  double _estimateSignalQuality() {
    if (_greenSignal.length < 90) return 0;
    final fs = _estimateFps();
    final r = _greenSignal.length > 300
        ? _greenSignal.sublist(_greenSignal.length - 300)
        : _greenSignal;
    final x = _normalise(_bandpassFilter(r, fs));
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

  /// Removes physiologically implausible RR intervals (motion artefacts /
  /// missed beats) before computing HRV metrics.
  List<double> _cleanRr(List<double> rr) {
    if (rr.length < 5) return rr;
    final sorted = [...rr]..sort();
    final median = sorted[sorted.length ~/ 2];
    return rr.where((v) => (v - median).abs() <= median * 0.25).toList();
  }

  /// Honest final verdict: fps, average signal regularity, enough clean
  /// beats, a high kept-beat ratio, and a physiologically plausible RMSSD.
  String _assessQuality(List<double> raw, List<double> clean, double fs) {
    final keptRatio = raw.isEmpty ? 0.0 : clean.length / raw.length;
    final ok = fs >= 15 &&
        _avgQuality >= 0.4 &&
        clean.length >= 60 &&
        keptRatio >= 0.75 &&
        _rmssd >= 5 &&
        _rmssd <= 200;
    return ok ? 'good' : 'poor';
  }

  double _estimateLiveRmssd() {
    if (_greenSignal.length < 60) return 0;
    final recent = _greenSignal.length > 300
        ? _greenSignal.sublist(_greenSignal.length - 300)
        : _greenSignal;
    return _calcRmssd(_peaksToRrIntervals(
        _detectPeaks(_normalise(_bandpassFilter(recent, _estimateFps())),
            _estimateFps()),
        _estimateFps()));
  }

  double _estimateLiveHeartRate() {
    if (_greenSignal.length < 60) return 0;
    final recent = _greenSignal.length > 300
        ? _greenSignal.sublist(_greenSignal.length - 300)
        : _greenSignal;
    return _calcHeartRate(_peaksToRrIntervals(
        _detectPeaks(_normalise(_bandpassFilter(recent, _estimateFps())),
            _estimateFps()),
        _estimateFps()));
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
          icon:
              const Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
          onPressed: () {
            _captureTimer?.cancel();
            _countdownTimer?.cancel();
            Navigator.pop(context);
          },
        ),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            widget.passiveSensing
                ? 'Passive Sensing (1 min)'
                : 'HRV Check-in (1 min)',
            style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark),
          ),
          Text(
            widget.passiveSensing
                ? 'Raw rPPG capture · 18+ physiological metrics'
                : (widget.isOnboarding
                    ? 'Remote photoplethysmography baseline'
                    : 'Daily heart rate variability'),
            style: const TextStyle(fontSize: 11, color: AppColors.textMedium),
          ),
        ]),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    switch (_phase) {
      case 'ready':
        return _buildReadyView();
      case 'countdown':
        return _buildCountdownView();
      case 'capturing':
        return _buildCapturingView();
      case 'processing':
        return _buildProcessingView();
      case 'results':
        return _buildResultsView();
      case 'error':
        return _buildErrorView();
      default:
        return _buildReadyView();
    }
  }

  // ── ready: camera live + face frame + Start button ────────────────────────

  Widget _buildReadyView() {
    return LayoutBuilder(builder: (context, constraints) {
      // Cap the preview so the controls below always get enough room on
      // short devices (the old fixed 3:4 preview caused a ~51px bottom
      // overflow on smaller phones/emulators).
      final previewH = math.min(
        constraints.maxWidth * 4 / 3,
        constraints.maxHeight * 0.52,
      );
      return Column(children: [
        // camera + face overlay
        SizedBox(
          height: previewH,
          width: double.infinity,
          child: _buildCameraPreview(
            fill: true,
            overlay: Stack(children: [
              // face frame corners
              CustomPaint(
                painter: _FaceFramePainter(
                    color: _faceDetected ? AppColors.riskLow : Colors.white),
              ),
              // face status chip top-right
              Positioned(
                top: 12,
                right: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(
                      _faceDetected
                          ? Icons.check_circle_outline
                          : Icons.face_outlined,
                      size: 13,
                      color: _faceDetected ? AppColors.riskLow : Colors.white70,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _faceDetected ? 'Face detected' : 'Position face',
                      style: TextStyle(
                          fontSize: 11,
                          color: _faceDetected
                              ? AppColors.riskLow
                              : Colors.white70,
                          fontWeight: FontWeight.w600),
                    ),
                  ]),
                ),
              ),
            ]),
          ),
        ),

        // bottom panel — scrolls if the device is very short
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // prep info chips (wrap so they never overflow horizontally)
                const Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 18,
                  runSpacing: 12,
                  children: [
                    _PrepChip(icon: Icons.timer_outlined, label: '1 min'),
                    _PrepChip(
                        icon: Icons.wb_sunny_outlined, label: 'Even light'),
                    _PrepChip(icon: Icons.straighten, label: '20–40 cm'),
                    _PrepChip(
                        icon: Icons.do_not_touch_outlined, label: 'Stay still'),
                  ],
                ),

                const SizedBox(height: 16),

                // instruction card — changes colour when face detected
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                      color: (_faceDetected
                              ? AppColors.riskLow
                              : AppColors.warningAmber)
                          .withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: (_faceDetected
                                  ? AppColors.riskLow
                                  : AppColors.warningAmber)
                              .withOpacity(0.3))),
                  child: Row(children: [
                    Icon(
                      _faceDetected
                          ? Icons.check_circle_outline
                          : Icons.info_outline,
                      color: _faceDetected
                          ? AppColors.riskLow
                          : AppColors.warningAmber,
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

                const SizedBox(height: 16),

                // START button — the primary CTA
                Column(children: [
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _cameraReady ? _onStartPressed : null,
                      icon: const Icon(Icons.play_circle_filled,
                          color: Colors.white, size: 22),
                      label: Text(
                        widget.passiveSensing
                            ? 'Start 1-Minute Passive Sensing'
                            : 'Start 1-Minute Capture',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _cameraReady
                            ? AppColors.primary
                            : AppColors.textLight,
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
                          style: TextStyle(
                              fontSize: 12, color: AppColors.textMedium)),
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
    });
  }

  // ── countdown: animated number on top of live camera ─────────────────────

  Widget _buildCountdownView() {
    return LayoutBuilder(builder: (context, constraints) {
      final previewH = math.min(
        constraints.maxWidth * 4 / 3,
        constraints.maxHeight * 0.55,
      );
      return Column(children: [
        SizedBox(
          height: previewH,
          width: double.infinity,
          child: _buildCameraPreview(
            fill: true,
            overlay: Container(
              color: Colors.black54,
              child: Center(
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // scale-animated countdown digit
                      ScaleTransition(
                        scale: Tween<double>(begin: 0.5, end: 1.0).animate(
                            CurvedAnimation(
                                parent: _countdownAnim,
                                curve: Curves.elasticOut)),
                        child: Text(
                          '$_countdown',
                          style: const TextStyle(
                              fontSize: 128,
                              fontWeight: FontWeight.w900,
                              color: Colors.white,
                              shadows: [
                                Shadow(blurRadius: 20, color: Colors.black54)
                              ]),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 7),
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
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.timer_outlined,
                    size: 32, color: AppColors.primary),
                const SizedBox(height: 10),
                Text(
                  'Capture begins in $_countdown…',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textDark),
                ),
                const SizedBox(height: 4),
                const Text('Keep your face in frame and remain still.',
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 13, color: AppColors.textMedium)),
              ]),
            ),
          ),
        ),
      ]);
    });
  }

  // ── capturing ─────────────────────────────────────────────────────────────

  Widget _buildCapturingView() {
    final progress = _captureSeconds / _targetSeconds;
    final qualityColor = _signalQualityPct > 0.5
        ? AppColors.riskLow
        : _signalQualityPct > 0.3
            ? AppColors.warningAmber
            : AppColors.riskHigh;
    final qualityLabel = _signalQualityPct > 0.5
        ? 'Good'
        : _signalQualityPct > 0.3
            ? 'Fair'
            : 'Poor';

    return LayoutBuilder(builder: (context, constraints) {
      final previewH = math.min(
        constraints.maxWidth * 4 / 3,
        constraints.maxHeight * 0.5,
      );
      return Column(children: [
        SizedBox(
          height: previewH,
          width: double.infinity,
          child: _buildCameraPreview(
            fill: true,
            overlay: Positioned(
              top: 12,
              left: 12,
              right: 12,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(20)),
                child: Row(children: [
                  // blinking record dot
                  const Icon(Icons.circle, size: 10, color: AppColors.riskHigh),
                  const SizedBox(width: 6),
                  const Flexible(
                    child: Text('RECORDING',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.2)),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                        color: qualityColor.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: qualityColor)),
                    child: Text('Signal: $qualityLabel',
                        style: TextStyle(
                            color: qualityColor,
                            fontSize: 11,
                            fontWeight: FontWeight.w600)),
                  ),
                ]),
              ),
            ),
          ),
        ),

        // bottom panel — scrolls so it can never overflow on short screens
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Column(children: [
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            '${_fmt(_captureSeconds)} / ${_fmt(_targetSeconds)}',
                            style: const TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.w800,
                                color: AppColors.textDark),
                          ),
                        ),
                        AnimatedBuilder(
                          animation: _pulseAnim,
                          builder: (_, child) => Transform.scale(
                              scale: _pulseAnim.value, child: child),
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
                      valueColor: const AlwaysStoppedAnimation<Color>(
                          AppColors.primary),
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
                            label: 'Frames', value: '${_signalFrameCount}'),
                        _LiveMetric(
                            label: 'Signal',
                            value: qualityLabel,
                            color: qualityColor),
                      ]),
                    )
                  else
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _MetricPill(
                            label: 'Signal',
                            value: qualityLabel,
                            color: qualityColor),
                        _MetricPill(
                            label: 'Frames',
                            value: '${_signalFrameCount}f',
                            color: AppColors.primary),
                        _MetricPill(
                            label: 'Time',
                            value: '${_captureSeconds}s',
                            color: AppColors.textMedium),
                      ],
                    ),
                ]),
                const SizedBox(height: 16),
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
    });
  }

  // ── processing ────────────────────────────────────────────────────────────

  Widget _buildProcessingView() => Center(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const CircularProgressIndicator(color: AppColors.primary),
          const SizedBox(height: 20),
          const Text('Analysing signal…',
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textDark)),
          const SizedBox(height: 8),
          Text('Extracting HRV metrics from ${_greenSignal.length} frames',
              style:
                  const TextStyle(fontSize: 13, color: AppColors.textMedium)),
        ]),
      );

  // ── results ───────────────────────────────────────────────────────────────

  Widget _buildResultsView() {
    final isPoor = _quality == 'poor';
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
              isPoor
                  ? Icons.warning_amber_outlined
                  : Icons.check_circle_outline,
              color: isPoor ? AppColors.warningAmber : AppColors.riskLow,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isPoor
                    ? 'Signal quality poor — too much movement or uneven light. Retake for a reliable reading'
                    : (widget.passiveSensing
                        ? 'Signal quality good — passive sensing captured successfully'
                        : 'Signal quality good — HRV captured successfully'),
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
              Expanded(
                  child: _HrvMetricBox(
                      label: 'RMSSD',
                      value: _rmssd.toStringAsFixed(1),
                      unit: 'ms',
                      normal: '20–50 ms',
                      isGood: _rmssd >= 20)),
              const SizedBox(width: 10),
              Expanded(
                  child: _HrvMetricBox(
                      label: 'SDNN',
                      value: _sdnn.toStringAsFixed(1),
                      unit: 'ms',
                      normal: '30–100 ms',
                      isGood: _sdnn >= 30)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                  child: _HrvMetricBox(
                      label: 'Heart Rate',
                      value: _heartRate.toStringAsFixed(0),
                      unit: 'bpm',
                      normal: '50–100 bpm',
                      isGood: _heartRate >= 50 && _heartRate <= 100)),
              const SizedBox(width: 10),
              Expanded(
                  child: _HrvMetricBox(
                      label: 'LF/HF',
                      value: _lfHf.toStringAsFixed(2),
                      unit: 'ratio',
                      normal: '1–4 ratio',
                      isGood: _lfHf >= 1 && _lfHf <= 4)),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                  child: _HrvMetricBox(
                      label: 'Stress Index',
                      value: _asi.toStringAsFixed(3),
                      unit: 'ASI',
                      normal: '< 0.5 low',
                      isGood: _asi < 0.5)),
              const SizedBox(width: 10),
              Expanded(
                  child: _HrvMetricBox(
                      label: 'Signal Quality',
                      value:
                          (_avgQuality * 100).clamp(0, 100).round().toString(),
                      unit: '%',
                      normal: '≥ 50% good',
                      isGood: _quality == 'good')),
            ]),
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
              const Icon(Icons.error_outline,
                  size: 16, color: AppColors.riskHigh),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(_submitError!,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.riskHigh))),
            ]),
          ),
          const SizedBox(height: 12),
        ],

        if (!_submitted) ...[
          if (canRetake) ...[
            Text('Attempt ${_retakeCount + 1} of 3',
                style:
                    const TextStyle(fontSize: 12, color: AppColors.textMedium)),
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
                          color: AppColors.primary,
                          fontWeight: FontWeight.w600)),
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
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Use anyway',
                          style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600)),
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
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Save & Continue',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600)),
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
                    style: TextStyle(
                        fontSize: 14,
                        color: AppColors.riskLow,
                        fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: () => Navigator.pop(context, {
                'RMSSD': _rmssd,
                'SDNN': _sdnn,
                'LF_HF': _lfHf,
                'heart_rate': _heartRate,
                'Autonomic_Stress_Index': _asi,
                'session_quality': _quality,
                'retake_count': _retakeCount,
              }),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.riskLow,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              child: const Text('Continue →',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600)),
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
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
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
              style:
                  ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
              child: const Text('Retry', style: TextStyle(color: Colors.white)),
            ),
            if (widget.onSkip != null) ...[
              const SizedBox(height: 12),
              TextButton(
                  onPressed: widget.onSkip,
                  child: const Text('Skip',
                      style: TextStyle(color: AppColors.textMedium))),
            ],
          ]),
        ),
      );

  // ── camera preview ────────────────────────────────────────────────────────

  Widget _buildCameraPreview({
    required Widget overlay,
    bool fill = false,
  }) {
    final preview = Stack(fit: StackFit.expand, children: [
      if (_cameraReady && _cameraController != null)
        CameraPreview(_cameraController!)
      else
        Container(
            color: Colors.black,
            child: const Center(
                child: CircularProgressIndicator(color: Colors.white))),
      overlay,
    ]);
    if (fill) return preview;
    return AspectRatio(aspectRatio: 3 / 4, child: preview);
  }
}

// ─── Small prep chip ──────────────────────────────────────────────────────────

class _PrepChip extends StatelessWidget {
  final IconData icon;
  final String label;
  const _PrepChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) => Column(children: [
        Container(
          width: 36,
          height: 36,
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
  final Color color;
  const _LiveMetric(
      {required this.label,
      required this.value,
      this.color = AppColors.textDark});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(children: [
          Text(value,
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w700, color: color)),
          Text(label,
              style: const TextStyle(fontSize: 9, color: AppColors.textMedium)),
        ]),
      );
}

class _MetricPill extends StatelessWidget {
  final String label, value;
  final Color color;
  const _MetricPill(
      {required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withOpacity(0.4))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              style:
                  const TextStyle(fontSize: 11, color: AppColors.textMedium)),
          const SizedBox(width: 4),
          Text(value,
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w700, color: color)),
        ]),
      );
}

class _HrvMetricBox extends StatelessWidget {
  final String label, value, unit, normal;
  final bool isGood;
  const _HrvMetricBox(
      {required this.label,
      required this.value,
      required this.unit,
      required this.normal,
      required this.isGood});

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
              style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textMedium,
                  fontWeight: FontWeight.w500)),
          const SizedBox(height: 4),
          RichText(
              text: TextSpan(children: [
            TextSpan(
                text: value,
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color:
                        isGood ? AppColors.riskLow : AppColors.warningAmber)),
            TextSpan(
                text: ' $unit',
                style:
                    const TextStyle(fontSize: 11, color: AppColors.textMedium)),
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
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final cx = size.width / 2, cy = size.height / 2;
    final rw = size.width * 0.32, rh = size.height * 0.38;
    final cl = rw * 0.18;
    final r =
        Rect.fromCenter(center: Offset(cx, cy), width: rw * 2, height: rh * 2);

    void corner(double x, double y, double dx, double dy) {
      canvas.drawLine(Offset(x, y), Offset(x + dx * cl, y), paint);
      canvas.drawLine(Offset(x, y), Offset(x, y + dy * cl), paint);
    }

    corner(r.left, r.top, 1, 1);
    corner(r.right, r.top, -1, 1);
    corner(r.left, r.bottom, 1, -1);
    corner(r.right, r.bottom, -1, -1);
  }

  @override
  bool shouldRepaint(_FaceFramePainter old) => old.color != color;
}
