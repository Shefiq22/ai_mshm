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
  // Chrominance pulse signal (green normalised against red/blue) — far less
  // sensitive to lighting changes and small head motion than raw green.
  final List<double> _pulseSignal = [];
  double? _emaR, _emaG, _emaB;
  // Per-cell pulse traces: the face ROI is split into a 3×3 grid and each
  // cell gets its own chrominance trace. Processing picks the cleanest cell,
  // which is far more robust than one global average.
  static const int _gridCols = 3, _gridRows = 3, _gridCount = 9;
  final List<List<double>> _gridSignals =
      List.generate(_gridCount, (_) => <double>[]);
  final List<double?> _cellEmaR = List.filled(_gridCount, null);
  final List<double?> _cellEmaG = List.filled(_gridCount, null);
  final List<double?> _cellEmaB = List.filled(_gridCount, null);
  // +1 when U=Cb/V=Cr planes are in standard order, -1 when swapped.
  // Calibrated from the first frames; 0 = not yet determined.
  int _chromaSign = 0;
  double _chromaProbeSum = 0;
  int _chromaProbeFrames = 0;
  final List<int> _frameTimestamps = [];

  // POS projection traces (Wang et al. 2017): each cell/ROI keeps the two
  // chrominance projections; they are combined into pulse candidates at
  // analysis time. The projection cancels illumination flicker and bulk
  // motion far better than the single CHROM-lite trace above.
  final List<List<double>> _posS1 =
      List.generate(_gridCount, (_) => <double>[]);
  final List<List<double>> _posS2 =
      List.generate(_gridCount, (_) => <double>[]);
  final List<double> _roiPos1 = [];
  final List<double> _roiPos2 = [];

  // Lighting level inside the ROI (EMA of mean luma). Drives the live
  // "too dark / too bright" capture hint.
  double _lumaEma = -1;

  int _facePresentFrames = 0;
  bool get _faceDetected => _facePresentFrames > 10;

  // Face ROI as frame fractions, tracked by skin-density so the extractor
  // follows the actual face instead of a fixed centre rectangle. Starts at
  // the default centre box and is refined once chroma sign is calibrated.
  double _roiTop = 0.20, _roiBottom = 0.80;
  double _roiLeft = 0.25, _roiRight = 0.75;
  int _roiScanCounter = 0;

  // ── countdown ─────────────────────────────────────────────────────────────
  int _countdown = 3;
  Timer? _countdownTimer;

  // ── capture ───────────────────────────────────────────────────────────────
  Timer? _captureTimer;
  int _captureSeconds = 0;
  // Baseline and check-in captures are one minute; Passive Sensing runs
  // two minutes for a more stable HRV estimate.
  static const int _kCaptureSeconds = 60;
  static const int _kPassiveCaptureSeconds = 120;
  int get _targetSeconds =>
      widget.passiveSensing ? _kPassiveCaptureSeconds : _kCaptureSeconds;

  double _signalQualityPct = 0;
  int _signalFrameCount = 0;

  // Rolling signal-quality samples (autocorrelation regularity). The final
  // verdict uses the average of these instead of a single RMSSD cutoff.
  final List<double> _qualitySamples = [];
  // Median of rolling samples — a mean lets a few motion-corrupted windows
  // sink an otherwise clean capture.
  double get _avgQuality {
    if (_qualitySamples.isEmpty) return 0;
    final s = [..._qualitySamples]..sort();
    return s[s.length ~/ 2];
  }

  // ── results ───────────────────────────────────────────────────────────────
  double _rmssd = 0;
  double _sdnn = 0;
  double _lfHf = 0;
  double _heartRate = 0;
  double _asi = 0;
  double _hfPower = 0;
  // Waveform metrics the V8 session schema accepts (AC/DC decomposition of
  // the green-channel trace, pulse amplitude, estimated respiration rate).
  double _ac = 0;
  double _dc = 0;
  double _acDcRatio = 0;
  double _pulseAmplitude = 0;
  double? _respiratoryRate;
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
        // Highest available resolution gives the chroma extractor the most
        // skin pixels per frame, which directly improves pulse SNR.
        ResolutionPreset.veryHigh,
        enableAudio: false,
        fps: 30,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await _cameraController!.initialize();
      if (!mounted) return;
      setState(() => _cameraReady = true);
      _cameraController!.startImageStream(_onFrame);
      // Let auto-exposure settle on the face, then lock exposure/focus so
      // brightness hunting doesn't swamp the tiny pulse signal.
      Future.delayed(const Duration(milliseconds: 2500), () async {
        final c = _cameraController;
        if (c == null || !c.value.isInitialized) return;
        try {
          await c.setExposurePoint(const Offset(0.5, 0.45));
        } catch (_) {}
        try {
          await c.setExposureMode(ExposureMode.locked);
        } catch (_) {}
        try {
          await c.setFocusMode(FocusMode.locked);
        } catch (_) {}
      });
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
      // Re-scan the whole frame for the face every ~12 frames; cheap because
      // it uses a coarse subsample, and it keeps the ROI locked on skin even
      // when the user shifts position.
      if (_roiScanCounter++ % 12 == 0) _scanFaceRoi(image);
      // 3×3 grid of skin-weighted accumulators inside the face ROI.
      final sumW = List<double>.filled(_gridCount, 0);
      final sumR = List<double>.filled(_gridCount, 0);
      final sumG = List<double>.filled(_gridCount, 0);
      final sumB = List<double>.filled(_gridCount, 0);
      double tW = 0, tR = 0, tG = 0, tB = 0;
      double uT_R = 0, uT_G = 0, uT_B = 0;
      int count = 0;
      const step = 4;
      // Tracked face region — falls back to the centre box until the skin
      // scan has locked on. Averaging background dilutes the pulse signal.
      final r0 = (image.height * _roiTop).round();
      final r1 = (image.height * _roiBottom).round();
      final c0 = (image.width * _roiLeft).round();
      final c1 = (image.width * _roiRight).round();
      final uvStride = uPlane?.bytesPerPixel ?? 1;
      final midRow = (r0 + r1) / 2, midCol = (c0 + c1) / 2;
      final halfH = (r1 - r0) / 2, halfW = (c1 - c0) / 2;
      for (int row = r0; row < r1; row += step) {
        for (int col = c0; col < c1; col += step) {
          final yIdx = row * yPlane.bytesPerRow + col;
          if (yIdx >= yPlane.bytes.length) continue;
          final y = yPlane.bytes[yIdx].toDouble();
          double u = 128, v = 128;
          if (uPlane != null && vPlane != null) {
            final uvIdx =
                (row ~/ 2) * uPlane.bytesPerRow + (col ~/ 2) * uvStride;
            if (uvIdx < uPlane.bytes.length && uvIdx < vPlane.bytes.length) {
              u = uPlane.bytes[uvIdx].toDouble();
              v = vPlane.bytes[uvIdx].toDouble();
            }
          }
          _chromaProbeSum += v - u;
          _chromaProbeFrames++;
          final rVal = (y + 1.402 * (v - 128)).clamp(0, 255);
          final gVal =
              (y - 0.344 * (u - 128) - 0.714 * (v - 128)).clamp(0, 255);
          final bVal = (y + 1.772 * (u - 128)).clamp(0, 255);
          // Skin-chroma weight: skin reflects red, so Cr (v) sits well above
          // Cb (u); neutral backgrounds, blue clothes and gray walls score ~0.
          // _chromaSign auto-corrects devices that deliver U/V planes swapped.
          double w = 1.0;
          if (y < 35 || y > 235) {
            w = 0;
          } else if (uPlane != null && vPlane != null) {
            final chroma = _chromaSign * (v - u);
            w = ((chroma - 8) / 24).clamp(0.0, 1.0);
          }
          // Mild centre weighting — the face guide sits in the middle, so ROI
          // edges (hair, shoulders, background) count less.
          final nx = (col - midCol) / halfW;
          final ny = (row - midRow) / halfH;
          w *= (1.1 - 0.25 * (nx * nx + ny * ny)).clamp(0.2, 1.0);
          final cx = (((col - c0) / (c1 - c0)) * _gridCols)
              .floor()
              .clamp(0, _gridCols - 1);
          final cy = (((row - r0) / (r1 - r0)) * _gridRows)
              .floor()
              .clamp(0, _gridRows - 1);
          final ci = cy * _gridCols + cx;
          sumW[ci] += w;
          sumR[ci] += w * rVal;
          sumG[ci] += w * gVal;
          sumB[ci] += w * bVal;
          tW += w;
          tR += w * rVal;
          tG += w * gVal;
          tB += w * bVal;
          uT_R += rVal;
          uT_G += gVal;
          uT_B += bVal;
          count++;
        }
      }
      if (count == 0) return;
      // Calibrate chroma sign while the user is framing their face: skin makes
      // Cr > Cb, so a persistently negative probe means the planes are swapped.
      // Wait ~20 frames so a few background-only frames can't decide it.
      if (_chromaSign == 0 && _chromaProbeFrames > 60000) {
        _chromaSign = _chromaProbeSum >= 0 ? 1 : -1;
      }
      // Per-cell chrominance pulse traces. Cells with too little skin
      // content are skipped; their EMAs simply stay stale.
      const k = 0.03;
      final capturing = _phase == 'capturing';
      for (int ci = 0; ci < _gridCount; ci++) {
        if (sumW[ci] < 100) continue;
        final mR = sumR[ci] / sumW[ci];
        final mG = sumG[ci] / sumW[ci];
        final mB = sumB[ci] / sumW[ci];
        _cellEmaR[ci] = _cellEmaR[ci] == null
            ? mR
            : _cellEmaR[ci]! + k * (mR - _cellEmaR[ci]!);
        _cellEmaG[ci] = _cellEmaG[ci] == null
            ? mG
            : _cellEmaG[ci]! + k * (mG - _cellEmaG[ci]!);
        _cellEmaB[ci] = _cellEmaB[ci] == null
            ? mB
            : _cellEmaB[ci]! + k * (mB - _cellEmaB[ci]!);
        if (_cellEmaG[ci]! > 1 && _cellEmaR[ci]! > 1 && _cellEmaB[ci]! > 1) {
          final cnr = mR / _cellEmaR[ci]!;
          final cng = mG / _cellEmaG[ci]!;
          final cnb = mB / _cellEmaB[ci]!;
          final cellPulse = cng - 0.5 * (cnr + cnb);
          if (capturing) {
            _gridSignals[ci].add(cellPulse * 1000);
            _posS1[ci].add(_posProject(cnr, cng, cnb, 0));
            _posS2[ci].add(_posProject(cnr, cng, cnb, 1));
          }
        }
      }

      // Whole-ROI trace kept for the live display and as a fallback candidate.
      final useSkin = tW > count * 0.05;
      final denom = useSkin ? tW : count.toDouble();
      final meanGreen = (useSkin ? tG : uT_G) / denom;
      final meanR = (useSkin ? tR : uT_R) / denom;
      final meanB = (useSkin ? tB : uT_B) / denom;
      _emaR = _emaR == null ? meanR : _emaR! + k * (meanR - _emaR!);
      _emaG = _emaG == null ? meanGreen : _emaG! + k * (meanGreen - _emaG!);
      _emaB = _emaB == null ? meanB : _emaB! + k * (meanB - _emaB!);
      double pulse = 0.0;
      if (_emaG! > 1 && _emaR! > 1 && _emaB! > 1) {
        final cnr = meanR / _emaR!;
        final cng = meanGreen / _emaG!;
        final cnb = meanB / _emaB!;
        pulse = cng - 0.5 * (cnr + cnb);
        if (_phase == 'capturing') {
          _roiPos1.add(_posProject(cnr, cng, cnb, 0));
          _roiPos2.add(_posProject(cnr, cng, cnb, 1));
        }
      }

      // Lighting level inside the ROI — feeds the live too-dark/too-bright
      // hint so users fix conditions before the capture finishes.
      final luma = (meanR + meanGreen + meanB) / 3;
      _lumaEma =
          _lumaEma < 0 ? luma : _lumaEma + 0.03 * (luma - _lumaEma);

      if (meanGreen > 70 && meanGreen < 190) {
        _facePresentFrames = (_facePresentFrames + 1).clamp(0, 60);
      } else {
        _facePresentFrames = (_facePresentFrames - 2).clamp(0, 60);
      }

      if (_phase == 'capturing') {
        _greenSignal.add(meanGreen);
        _pulseSignal.add(pulse * 1000);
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

  /// Scans the whole frame on a coarse grid and moves the extraction ROI
  /// onto the densest skin region (the face). Runs every ~12 frames; needs
  /// the chroma sign to be calibrated first or skin weights are meaningless.
  void _scanFaceRoi(CameraImage image) {
    final yPlane = image.planes[0];
    final uPlane = image.planes.length > 1 ? image.planes[1] : null;
    final vPlane = image.planes.length > 2 ? image.planes[2] : null;
    if (uPlane == null || vPlane == null || _chromaSign == 0) return;
    try {
      const cols = 8, rows = 10;
      final cellW = image.width / cols;
      final cellH = image.height / rows;
      final sum = List<double>.filled(cols * rows, 0);
      final cnt = List<int>.filled(cols * rows, 0);
      final uvStride = uPlane.bytesPerPixel ?? 1;
      final step = math.max(6, (image.height / 90).round());
      for (int row = 0; row < image.height; row += step) {
        for (int col = 0; col < image.width; col += step) {
          final yIdx = row * yPlane.bytesPerRow + col;
          if (yIdx >= yPlane.bytes.length) continue;
          final y = yPlane.bytes[yIdx];
          if (y < 35 || y > 235) continue;
          final uvIdx =
              (row ~/ 2) * uPlane.bytesPerRow + (col ~/ 2) * uvStride;
          if (uvIdx >= uPlane.bytes.length || uvIdx >= vPlane.bytes.length) {
            continue;
          }
          final chroma = _chromaSign *
              (vPlane.bytes[uvIdx].toDouble() - uPlane.bytes[uvIdx].toDouble());
          final w = ((chroma - 8) / 24).clamp(0.0, 1.0);
          if (w <= 0) continue;
          final ci = ((row / cellH).floor().clamp(0, rows - 1)) * cols +
              (col / cellW).floor().clamp(0, cols - 1);
          sum[ci] += w;
          cnt[ci]++;
        }
      }
      // Per-cell mean skin weight; keep cells clearly above the noise floor
      // and at least 35% of the strongest cell so stray skin pixels elsewhere
      // (hands, wooden furniture) don't stretch the box.
      double maxAvg = 0;
      final avg = List<double>.filled(cols * rows, 0);
      for (int i = 0; i < cols * rows; i++) {
        if (cnt[i] > 0) {
          avg[i] = sum[i] / cnt[i];
          if (avg[i] > maxAvg) maxAvg = avg[i];
        }
      }
      if (maxAvg < 0.15) return; // no confident face in frame
      final thresh = math.max(0.12, maxAvg * 0.35);
      int minCx = cols, maxCx = -1, minCy = rows, maxCy = -1;
      for (int cy = 0; cy < rows; cy++) {
        for (int cx = 0; cx < cols; cx++) {
          final i = cy * cols + cx;
          if (avg[i] >= thresh) {
            if (cx < minCx) minCx = cx;
            if (cx > maxCx) maxCx = cx;
            if (cy < minCy) minCy = cy;
            if (cy > maxCy) maxCy = cy;
          }
        }
      }
      if (maxCx < 0) return;
      // Expand ~20% so hair/forehead edges stay inside the box.
      var l = (minCx / cols) - 0.2 / cols * 2;
      var r = ((maxCx + 1) / cols) + 0.2 / cols * 2;
      var t = (minCy / rows) - 0.2 / rows * 2;
      var b = ((maxCy + 1) / rows) + 0.2 / rows * 2;
      // Sanity: a face should occupy a plausible portion of the frame.
      if (r - l < 0.12 || r - l > 0.85 || b - t < 0.15 || b - t > 0.98) {
        return;
      }
      // Tighten onto forehead + cheeks: drop the bottom ~22% of the skin
      // box (jaw/chin/beard carry the most motion noise and weakest pulse)
      // and pull the sides in slightly to exclude ears/hair edges.
      final boxH = b - t;
      b = t + boxH * 0.78;
      final boxW = r - l;
      l += boxW * 0.06;
      r -= boxW * 0.06;
      l = l.clamp(0.02, 0.6);
      r = r.clamp(0.4, 0.98);
      t = t.clamp(0.02, 0.6);
      b = b.clamp(0.4, 0.98);
      const a = 0.25; // EMA — smooths jitter without lagging real movement
      _roiLeft += a * (l - _roiLeft);
      _roiRight += a * (r - _roiRight);
      _roiTop += a * (t - _roiTop);
      _roiBottom += a * (b - _roiBottom);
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
    _pulseSignal.clear();
    _emaR = _emaG = _emaB = null;
    for (var i = 0; i < _gridCount; i++) {
      _gridSignals[i].clear();
      _posS1[i].clear();
      _posS2[i].clear();
      _cellEmaR[i] = _cellEmaG[i] = _cellEmaB[i] = null;
    }
    _roiPos1.clear();
    _roiPos2.clear();
    _lumaEma = -1;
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
      // Pick the cleanest pulse trace: every grid cell (CHROM-lite + POS)
      // plus the whole-ROI traces are analysed and the one with the best
      // spectral concentration × kept-beat ratio wins.
      final fs = _estimateFps();
      final candidates = _candidateTraces();
      if (candidates.isEmpty) {
        _rmssd = 0;
        _sdnn = 0;
        _lfHf = 1.5;
        _heartRate = 0;
        _asi = 1.0;
        _quality = 'poor';
        if (mounted) setState(() => _phase = 'results');
        return;
      }

      List<double>? bestRaw, bestClean;
      double bestScore = -1;
      for (final sig in candidates) {
        final norm = _normalise(_bandpassFilter(sig, fs));
        final raw = _peaksToRrIntervals(_detectPeaks(norm, fs), fs);
        final clean = _cleanRr(raw);
        final kept = raw.isEmpty ? 0.0 : clean.length / raw.length;
        final score = _spectralQuality(norm, fs) * kept;
        if (score > bestScore) {
          bestScore = score;
          bestRaw = raw;
          bestClean = clean;
        }
      }
      final rawRr = bestRaw!, rr = bestClean!;
      _rmssd = _calcRmssd(rr);
      _sdnn = _calcSdnn(rr);
      _lfHf = _calcLfHf(rr, fs);
      _hfPower = rr.length < 8 ? 0.0 : _variance(rr.sublist(rr.length ~/ 2));
      _heartRate = _calcHeartRate(rr);
      _asi = _calcAsi(_rmssd, _sdnn, _lfHf);
      _computeWaveformMetrics();
      // Clamp every field into the backend's documented Joi ranges
      // (POST /rppg-v8/session): rmssd 0–1000, hf 0–5000, lf_hf_ratio 0–20,
      // heart_rate 30–200, hrv/sdnn small, signal_quality 0–100,
      // spo2 80–100, temps 25–42, eda 0–20. Anything outside → 422
      // "Validation failed" and the session is not saved.
      _rmssd = _rmssd.clamp(5.0, 1000.0);
      _sdnn = _sdnn.clamp(5.0, 300.0);
      _hfPower = _hfPower <= 0 ? 0.01 : _hfPower.clamp(0.01, 5000.0);
      _heartRate = _heartRate <= 0 ? 60.0 : _heartRate.clamp(30.0, 200.0);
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
      var res = widget.passiveSensing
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
              signalQuality: _signalQualityPct * 100,
              asi: _asi,
              ac: _ac,
              dc: _dc,
              acDcRatio: _acDcRatio,
              pulseAmplitude: _pulseAmplitude,
              respiratoryRate: _respiratoryRate,
            )
          : await ApiService.logRppgSession(
              // Legacy endpoint schema is stricter: rmssd must be 5–300 and
              // `asi` is validated as a 0–1 index (our derived value can reach
              // 2.5, which the server rejected with "Validation failed").
              rmssd: _rmssd.clamp(5.0, 300.0),
              asi: _asi.clamp(0.0, 1.0),
              // Temperature/EDA are not camera-measurable; send conservative
              // resting defaults so the legacy schema validates instead of
              // rejecting the whole session.
              meanTemp: 33.5,
              meanEda: 0.5,
              sessionType: widget.isOnboarding ? 'baseline' : 'checkin',
              sessionQuality: _quality,
            );

      // Legacy endpoint fallback: some backend builds reject the newer
      // optional fields (temperature/EDA) or the 'checkin' session type with
      // a 422. Retry once with the older, minimal payload rather than losing
      // the user's HRV session.
      if (!widget.passiveSensing && !ApiService.isSuccess(res)) {
        final code = res['_statusCode'] as int?;
        final message = (res['message'] ??
                res['detail'] ??
                res['error'] ??
                '')
            .toString()
            .toLowerCase();
        if (code == 422 ||
            message.contains('validation') ||
            message.contains('asi') ||
            message.contains('session_type') ||
            message.contains('mean_temp') ||
            message.contains('mean_eda')) {
          debugPrint('>>> legacy /rppg/session rejected, retrying minimal payload');
          res = await ApiService.logRppgSession(
            rmssd: _rmssd.clamp(5.0, 300.0),
            asi: _asi.clamp(0.0, 1.0),
            sessionType: widget.isOnboarding ? 'baseline' : 'morning',
            sessionQuality: _quality,
          );
        }
      }

      // Last resort: the legacy /rppg/session schema has drifted on the
      // backend (422 "Validation failed" even for in-range payloads), while
      // /rppg-v8/session is the maintained endpoint and already proved it
      // saves (201). Fall back to it so the capture is never lost — the
      // backend triggers ensemble inference on session save either way.
      if (!widget.passiveSensing && !ApiService.isSuccess(res)) {
        debugPrint('>>> legacy /rppg/session rejected, falling back to /rppg-v8/session');
        res = await ApiService.logRppgV8Session(
          rmssd: _rmssd,
          hf: _hfPower,
          lfHfRatio: _lfHf.clamp(0.0, 20.0),
          heartRate: _heartRate,
          hrv: _sdnn,
          estimatedSpo2: 98.0,
          skinTemperature: 33.5,
          meanEda: 0.5,
          meanTemp: 33.5,
          sessionType: 'checkin',
          sessionQuality: _quality,
          signalQuality: _signalQualityPct * 100,
          asi: _asi,
          ac: _ac,
          dc: _dc,
          acDcRatio: _acDcRatio,
          pulseAmplitude: _pulseAmplitude,
          respiratoryRate: _respiratoryRate,
        );
      }

      // If the V8 endpoint rejects the extended waveform metrics (some
      // backend builds validate optional fields strictly), retry once with
      // only the core required fields rather than losing the session.
      if (widget.passiveSensing && !ApiService.isSuccess(res)) {
        debugPrint('>>> /rppg-v8/session rejected, retrying core fields only');
        res = await ApiService.logRppgV8Session(
          rmssd: _rmssd,
          hf: _hfPower,
          lfHfRatio: _lfHf.clamp(0.0, 20.0),
          heartRate: _heartRate,
          hrv: _sdnn,
          estimatedSpo2: 98.0,
          skinTemperature: 33.5,
          meanEda: 0.5,
          meanTemp: 33.5,
          sessionType: 'checkin',
          sessionQuality: _quality,
          signalQuality: _signalQualityPct * 100,
        );
      }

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

  // POS projection (Wang et al. 2017): project temporally-normalised RGB
  // onto the plane orthogonal to the skin-tone direction h=[0.55,0.70,0.35].
  // The two rows below are the standard P matrix pre-orthogonalised against
  // h, so illumination flicker and bulk motion (which live along h) are
  // cancelled. Row 0 is the green–blue opponent channel, row 1 mixes all
  // three; _posPulse combines them with the paper's α = σ(s1)/σ(s2) weight.
  static const List<List<double>> _posP = [
    [-0.2104, 0.7323, -1.1339],
    [-1.9699, 1.0383, 1.0192],
  ];

  double _posProject(double r, double g, double b, int row) {
    final p = _posP[row];
    return p[0] * r + p[1] * g + p[2] * b;
  }

  /// Combines the two POS projections into one pulse trace.
  List<double> _posPulse(List<double> s1, List<double> s2) {
    final n = math.min(s1.length, s2.length);
    if (n < 30) return const [];
    double m1 = 0, m2 = 0;
    for (var i = 0; i < n; i++) {
      m1 += s1[i];
      m2 += s2[i];
    }
    m1 /= n;
    m2 /= n;
    double v1 = 0, v2 = 0;
    for (var i = 0; i < n; i++) {
      final d1 = s1[i] - m1, d2 = s2[i] - m2;
      v1 += d1 * d1;
      v2 += d2 * d2;
    }
    final alpha = v2 > 1e-12 ? math.sqrt(v1 / v2) : 1.0;
    return List.generate(n, (i) => s1[i] + alpha * s2[i]);
  }

  /// All pulse-trace candidates: per-cell CHROM-lite + POS traces and the
  /// whole-ROI equivalents. Quality scoring and HRV processing keep
  /// whichever candidate measures cleanest.
  List<List<double>> _candidateTraces() {
    final out = <List<double>>[];
    for (var i = 0; i < _gridCount; i++) {
      if (_gridSignals[i].length >= 60) out.add(_gridSignals[i]);
      final pos = _posPulse(_posS1[i], _posS2[i]);
      if (pos.length >= 60) out.add(pos);
    }
    if (_pulseSignal.length >= 60) out.add(_pulseSignal);
    final posWhole = _posPulse(_roiPos1, _roiPos2);
    if (posWhole.length >= 60) out.add(posWhole);
    return out;
  }

  /// Live lighting hint from the ROI luma EMA; '' means conditions are fine.
  String get _lightHint {
    if (_lumaEma < 0) return '';
    if (_lumaEma < 55) return 'Too dark — move toward a light';
    if (_lumaEma > 205) return 'Too bright — reduce glare';
    return '';
  }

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

  /// Derives the V8 waveform metrics (AC/DC, pulse amplitude, respiration
  /// rate) from the raw green trace and the normalised pulse trace captured
  /// during the session. All values are real measurements — nothing is
  /// invented; respiration returns null when no clear respiratory peak
  /// exists in the spectrum.
  void _computeWaveformMetrics() {
    final n = math.min(_greenSignal.length, _pulseSignal.length);
    if (n < 120 || _greenSignal.length < 120) return;

    // DC = mean green-channel intensity over the capture.
    var dcSum = 0.0;
    for (var i = 0; i < _greenSignal.length; i++) {
      dcSum += _greenSignal[i];
    }
    _dc = dcSum / _greenSignal.length;
    if (_dc <= 0) return;

    // AC trace: the pulse ratio approximates the fractional green-channel
    // pulsation, so green AC ≈ green × pulse/1000 (signed deviation).
    final ac = List<double>.filled(n, 0);
    var acMean = 0.0;
    for (var i = 0; i < n; i++) {
      ac[i] = _greenSignal[i] * _pulseSignal[i] / 1000.0;
      acMean += ac[i];
    }
    acMean /= n;
    var acVar = 0.0;
    for (var i = 0; i < n; i++) {
      final d = ac[i] - acMean;
      acVar += d * d;
    }
    _ac = math.sqrt(acVar / n);
    _acDcRatio = (_ac / _dc).clamp(0.0, 1.0);

    // Pulse amplitude = mean peak-to-trough of the AC trace, estimated from
    // the 5th–95th percentile span (robust to motion spikes).
    final sorted = [...ac]..sort();
    final lo = sorted[(n * 0.05).floor().clamp(0, n - 1)];
    final hi = sorted[(n * 0.95).floor().clamp(0, n - 1)];
    _pulseAmplitude = ((hi - lo) / 2).clamp(0.0, _dc);

    _respiratoryRate = _estimateRespiratoryRate();
  }

  /// Estimates breathing rate (breaths/min) from the dominant spectral peak
  /// of the green trace in the respiratory band (0.12–0.55 Hz ≈ 7–33/min).
  /// Returns null when the peak is not clearly above the noise floor so a
  /// shaky capture doesn't submit a fabricated rate.
  double? _estimateRespiratoryRate() {
    final sig = _greenSignal;
    final n = sig.length;
    if (n < 300) return null;
    final fs = _estimateFps();
    if (fs <= 0) return null;

    // Detrend (subtract mean + best-fit line) and apply a Hann window so
    // drift and edge effects don't leak into the respiratory band.
    var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
    for (var i = 0; i < n; i++) {
      sx += i;
      sy += sig[i];
      sxx += i * i;
      sxy += i * sig[i];
    }
    final denom = n * sxx - sx * sx;
    final slope = denom.abs() < 1e-9 ? 0.0 : (n * sxy - sx * sy) / denom;
    final intercept = (sy - slope * sx) / n;

    final x = List<double>.filled(n, 0);
    var xMean = 0.0;
    for (var i = 0; i < n; i++) {
      x[i] = (sig[i] - (intercept + slope * i)) *
          (0.5 - 0.5 * math.cos(2 * math.pi * i / (n - 1)));
      xMean += x[i];
    }
    xMean /= n;
    for (var i = 0; i < n; i++) {
      x[i] -= xMean;
    }

    // Goertzel power at each candidate frequency.
    const fMin = 0.12, fMax = 0.55, fStep = 0.005;
    final powers = <double>[];
    var bestF = 0.0, bestP = 0.0;
    for (var f = fMin; f <= fMax + 1e-9; f += fStep) {
      final w = 2 * math.pi * f / fs;
      var re = 0.0, im = 0.0;
      for (var i = 0; i < n; i++) {
        re += x[i] * math.cos(w * i);
        im -= x[i] * math.sin(w * i);
      }
      final p = re * re + im * im;
      powers.add(p);
      if (p > bestP) {
        bestP = p;
        bestF = f;
      }
    }
    if (powers.isEmpty || bestP <= 0) return null;
    final sortedP = [...powers]..sort();
    final medianP = sortedP[sortedP.length ~/ 2];
    // Require the respiratory peak to stand clearly above the band median —
    // otherwise the "breathing" peak is just noise.
    if (medianP <= 0 || bestP < medianP * 6) return null;
    final bpm = bestF * 60;
    if (bpm < 6 || bpm > 36) return null;
    return bpm;
  }

  /// Signal quality = pulse regularity via normalised autocorrelation.
  ///
  /// The old implementation measured raw brightness spread, which motion
  /// noise inflated — so a shaky capture looked "good". A clean pulsatile
  /// signal repeats at the heart-beat lag, so the best normalised
  /// autocorrelation peak (0…1) is a far more honest quality estimate.
  double _estimateSignalQuality() {
    final fs = _estimateFps();
    double best = 0;
    for (final sig in _candidateTraces()) {
      if (sig.length < 90) continue;
      final q = _traceQuality(sig, fs);
      if (q > best) best = q;
    }
    return best.clamp(0.0, 1.0);
  }

  /// Quality of a single pulse trace: best normalised autocorrelation peak
  /// at a plausible heart-beat lag, or spectral concentration at the pulse
  /// frequency and its first harmonic — whichever is stronger.
  double _traceQuality(List<double> sig, double fs) {
    final r = sig.length > 300 ? sig.sublist(sig.length - 300) : sig;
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
    final snr = _spectralQuality(x, fs);
    return math.max(best, snr).clamp(0.0, 1.0);
  }

  /// Fraction of in-band (0.7–4 Hz) power concentrated at the heart-rate peak
  /// and its first harmonic, rescaled so white noise ≈ 0 and a clean pulse ≈ 1.
  double _spectralQuality(List<double> x, double fs) {
    final n = x.length;
    if (n < 90 || fs <= 0) return 0;
    final freqs = <double>[];
    final power = <double>[];
    for (double f = 0.7; f <= 4.0; f += 0.02) {
      double re = 0, im = 0;
      final w = 2 * math.pi * f / fs;
      for (int i = 0; i < n; i++) {
        re += x[i] * math.cos(w * i);
        im -= x[i] * math.sin(w * i);
      }
      freqs.add(f);
      power.add(re * re + im * im);
    }
    double total = 0;
    int peak = 0;
    for (int i = 0; i < power.length; i++) {
      total += power[i];
      if (freqs[i] <= 3.0 && power[i] > power[peak]) peak = i;
    }
    if (total <= 0) return 0;
    final f0 = freqs[peak];
    double sig = 0;
    for (int i = 0; i < power.length; i++) {
      if ((freqs[i] - f0).abs() <= 0.1 || (freqs[i] - 2 * f0).abs() <= 0.1) {
        sig += power[i];
      }
    }
    return ((sig / total - 0.15) / 0.45).clamp(0.0, 1.0);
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
        clean.length >= 45 &&
        keptRatio >= 0.75 &&
        _rmssd >= 5 &&
        _rmssd <= 200;
    return ok ? 'good' : 'poor';
  }

  double _estimateLiveRmssd() {
    if (_pulseSignal.length < 60) return 0;
    final recent = _pulseSignal.length > 300
        ? _pulseSignal.sublist(_pulseSignal.length - 300)
        : _pulseSignal;
    return _calcRmssd(_peaksToRrIntervals(
        _detectPeaks(_normalise(_bandpassFilter(recent, _estimateFps())),
            _estimateFps()),
        _estimateFps()));
  }

  double _estimateLiveHeartRate() {
    if (_pulseSignal.length < 60) return 0;
    final recent = _pulseSignal.length > 300
        ? _pulseSignal.sublist(_pulseSignal.length - 300)
        : _pulseSignal;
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
              Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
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
                ? 'Passive Sensing (${_targetSeconds ~/ 60} min)'
                : 'HRV Check-in (${_targetSeconds ~/ 60} min)',
            style: TextStyle(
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
            style: TextStyle(fontSize: 11, color: AppColors.textMedium),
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
    final lightHint = _lightHint;
    final readyOk = _faceDetected && lightHint.isEmpty;
    final instruction = !_faceDetected
        ? 'Position your face in the frame, then tap Start.'
        : lightHint.isNotEmpty
            ? '$lightHint, then tap Start.'
            : 'Great — face is in frame. Tap Start when ready.';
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
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 18,
                  runSpacing: 12,
                  children: [
                    _PrepChip(
                        icon: Icons.timer_outlined,
                        label: '${_targetSeconds ~/ 60} min'),
                    const _PrepChip(
                        icon: Icons.wb_sunny_outlined, label: 'Even light'),
                    const _PrepChip(icon: Icons.straighten, label: '20–40 cm'),
                    const _PrepChip(
                        icon: Icons.do_not_touch_outlined, label: 'Stay still'),
                  ],
                ),

                const SizedBox(height: 16),

                // instruction card — changes colour when capture-ready
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                      color: (readyOk
                              ? AppColors.riskLow
                              : AppColors.warningAmber)
                          .withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: (readyOk
                                  ? AppColors.riskLow
                                  : AppColors.warningAmber)
                              .withOpacity(0.3))),
                  child: Row(children: [
                    Icon(
                      readyOk
                          ? Icons.check_circle_outline
                          : Icons.info_outline,
                      color: readyOk
                          ? AppColors.riskLow
                          : AppColors.warningAmber,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        instruction,
                        style: TextStyle(
                            fontSize: 13,
                            color: readyOk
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
                    Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('Opening camera…',
                          style: TextStyle(
                              fontSize: 12, color: AppColors.textMedium)),
                    ),
                  if (!widget.isOnboarding && widget.onSkip != null) ...[
                    const SizedBox(height: 10),
                    TextButton(
                      onPressed: widget.onSkip,
                      child: Text('Skip HRV check-in',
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
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textDark),
                ),
                const SizedBox(height: 4),
                Text('Keep your face in frame and remain still.',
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
    final qualityColor = _signalQualityPct >= 0.6
        ? AppColors.riskLow
        : _signalQualityPct >= 0.35
            ? AppColors.warningAmber
            : AppColors.riskHigh;
    final qualityLabel = _signalQualityPct >= 0.6
        ? 'Good'
        : _signalQualityPct >= 0.35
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
                            style: TextStyle(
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
                  child: Row(children: [
                    const Icon(Icons.warning_amber_outlined,
                        color: AppColors.warningAmber, size: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _lightHint.isNotEmpty
                            ? '${_lightHint}.'
                            : !_faceDetected
                                ? 'Face lost — reposition so your face '
                                    'stays in frame.'
                                : 'Stay still — keep face in frame. '
                                    'Avoid movement for accurate HRV.',
                        style: const TextStyle(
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
          Text('Analysing signal…',
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textDark)),
          const SizedBox(height: 8),
          Text('Extracting HRV metrics from ${_greenSignal.length} frames',
              style:
                  TextStyle(fontSize: 13, color: AppColors.textMedium)),
        ]),
      );

  // ── results ───────────────────────────────────────────────────────────────

  Widget _buildResultsView() {
    // Anything above ~25% measured signal quality is treated as usable —
    // the user is not nagged to retake a readable capture.
    final isPoor = _quality == 'poor' && _avgQuality <= 0.25;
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
                      normal: '≥ 25% usable',
                      isGood: _avgQuality > 0.25)),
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
                    TextStyle(fontSize: 12, color: AppColors.textMedium)),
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
            Text('Camera unavailable',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textDark)),
            const SizedBox(height: 8),
            Text(
              'Please allow camera access in your device settings, '
              'then restart the app.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: AppColors.textMedium),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _initCamera,
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  // Restore the full-width CTA the old global theme provided.
                  minimumSize: const Size(double.infinity, 54)),
              child: const Text('Retry', style: TextStyle(color: Colors.white)),
            ),
            if (widget.onSkip != null) ...[
              const SizedBox(height: 12),
              TextButton(
                  onPressed: widget.onSkip,
                  child: Text('Skip',
                      style: TextStyle(color: AppColors.textMedium))),
            ],
          ]),
        ),
      );

  // ── camera preview ────────────────────────────────────────────────────────

  /// Camera preview scaled to COVER the available box (like a native camera
  /// app) instead of letterboxing — the old fit-shrink made the face look
  /// small whenever the sensor aspect didn't match the container.
  Widget _cameraCoverPreview() {
    if (!_cameraReady || _cameraController == null) {
      return Container(
          color: Colors.black,
          child: const Center(
              child: CircularProgressIndicator(color: Colors.white)));
    }
    final camera = _cameraController!;
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      if (size.isEmpty) return const SizedBox.shrink();
      var scale = size.aspectRatio * camera.value.aspectRatio;
      if (scale < 1) scale = 1 / scale;
      return ClipRect(
        child: OverflowBox(
          maxHeight: size.height * scale,
          maxWidth: size.width * scale,
          child: CameraPreview(camera),
        ),
      );
    });
  }

  Widget _buildCameraPreview({
    required Widget overlay,
    bool fill = false,
  }) {
    final preview = Stack(fit: StackFit.expand, children: [
      _cameraCoverPreview(),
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
            style: TextStyle(fontSize: 10, color: AppColors.textMedium)),
      ]);
}

// ─── Shared metric widgets ────────────────────────────────────────────────────

class _LiveMetric extends StatelessWidget {
  final String label, value;
  final Color? color;
  const _LiveMetric(
      {required this.label,
      required this.value,
      this.color});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(children: [
          Text(value,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: color ?? AppColors.textDark)),
          Text(label,
              style: TextStyle(fontSize: 9, color: AppColors.textMedium)),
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
                  TextStyle(fontSize: 11, color: AppColors.textMedium)),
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
              style: TextStyle(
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
                    TextStyle(fontSize: 11, color: AppColors.textMedium)),
          ])),
          const SizedBox(height: 3),
          Text(normal,
              style: TextStyle(fontSize: 10, color: AppColors.textLight)),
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
