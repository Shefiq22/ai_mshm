import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

import 'routes.dart';

enum _GatePhase { checking, downloading, restarting, manualRestart, failed }

/// Full-screen update gate. Shown instead of the app whenever a newer
/// patch exists. There is no way past this screen until the update has
/// been downloaded and the app restarted onto it.
class UpdateGateScreen extends StatefulWidget {
  const UpdateGateScreen({super.key});

  @override
  State<UpdateGateScreen> createState() => _UpdateGateScreenState();
}

class _UpdateGateScreenState extends State<UpdateGateScreen> {
  static const _systemChannel = MethodChannel('ai_mshm/system');
  final ShorebirdUpdater _updater = ShorebirdUpdater();

  _GatePhase _phase = _GatePhase.checking;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _runUpdateFlow();
  }

  Future<void> _runUpdateFlow() async {
    if (!mounted) return;
    setState(() {
      _phase = _GatePhase.checking;
      _errorMessage = null;
    });

    // Updater missing (debug build / non-Shorebird build): never trap the
    // user behind an update that cannot be installed.
    if (!_updater.isAvailable) {
      await _continueIntoApp();
      return;
    }

    try {
      final status = await _updater.checkForUpdate();
      if (!mounted) return;

      switch (status) {
        case UpdateStatus.restartRequired:
          await _restartApp();
          break;
        case UpdateStatus.outdated:
          if (!mounted) return;
          setState(() => _phase = _GatePhase.downloading);
          await _updater.update();
          await _restartApp();
          break;
        case UpdateStatus.upToDate:
        case UpdateStatus.unavailable:
          await _continueIntoApp();
          break;
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _GatePhase.failed;
        _errorMessage =
            "We couldn't download the update. Please check your connection and try again.";
      });
    }
  }

  Future<void> _restartApp() async {
    if (!mounted) return;
    setState(() => _phase = _GatePhase.restarting);
    try {
      // Native side relaunches the process so the new patch loads.
      await _systemChannel.invokeMethod<void>('restartApp');
    } catch (_) {}

    // Still here (e.g. platform cannot self-restart): ask the user.
    if (mounted) {
      setState(() => _phase = _GatePhase.manualRestart);
    }
  }

  Future<void> _continueIntoApp() async {
    if (!mounted) return;
    // Don't dump a logged-in user to welcome; let splash decide the right route.
    Navigator.of(context).pushReplacementNamed(AppRoutes.splash);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false, // Block system back gesture/button.
      child: Scaffold(
        backgroundColor: const Color(0xFFECEEF2),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
              child: Container(
                width: 340,
                padding:
                    const EdgeInsets.symmetric(horizontal: 32, vertical: 44),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5F6FA),
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.07),
                      blurRadius: 32,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.09),
                            blurRadius: 12,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: Image.asset(
                          'assets/images/landing.png',
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Text(
                      'AIMHER Health',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1A1A1A),
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Update Required',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1A2B2B),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'A new version of AIMHER Health is available. You must '
                      'update before you can continue using the app.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        color: Color(0xFF666666),
                      ),
                    ),
                    const SizedBox(height: 28),
                    _buildPhaseBody(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPhaseBody() {
    switch (_phase) {
      case _GatePhase.checking:
        return const Column(
          children: [
            SizedBox(
              width: 30,
              height: 30,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
            SizedBox(height: 16),
            _StatusLabel('CHECKING FOR UPDATES'),
          ],
        );

      case _GatePhase.downloading:
        return Column(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: const SizedBox(
                height: 5,
                child: LinearProgressIndicator(
                  value: null,
                  backgroundColor: Color(0xFFDDDDDD),
                  valueColor: AlwaysStoppedAnimation<Color>(Color(0xFFA78BFA)),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const _StatusLabel('DOWNLOADING UPDATE'),
            const SizedBox(height: 8),
            const Text(
              'Please keep the app open.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF999999)),
            ),
          ],
        );

      case _GatePhase.restarting:
        return const Column(
          children: [
            SizedBox(
              width: 30,
              height: 30,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
            SizedBox(height: 16),
            _StatusLabel('FINISHING UPDATE'),
          ],
        );

      case _GatePhase.manualRestart:
        return Column(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(
                color: Color(0xFFDCFCE7),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.check_rounded,
                  color: Color(0xFF16A34A), size: 30),
            ),
            const SizedBox(height: 16),
            const _StatusLabel('UPDATE READY'),
            const SizedBox(height: 8),
            const Text(
              'Close and reopen AIMHER Health to finish updating.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                fontWeight: FontWeight.w600,
                color: Color(0xFF333333),
              ),
            ),
            const SizedBox(height: 22),
            _GradientButton(label: 'RESTART NOW', onPressed: _restartApp),
          ],
        );

      case _GatePhase.failed:
        return Column(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(
                color: Color(0xFFFEE2E2),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.cloud_off_rounded,
                  color: Color(0xFFDC2626), size: 28),
            ),
            const SizedBox(height: 16),
            const _StatusLabel('UPDATE FAILED'),
            const SizedBox(height: 8),
            Text(
              _errorMessage ?? 'Something went wrong. Please try again.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                height: 1.45,
                color: Color(0xFF666666),
              ),
            ),
            const SizedBox(height: 22),
            _GradientButton(label: 'TRY AGAIN', onPressed: _runUpdateFlow),
          ],
        );
    }
  }
}

class _StatusLabel extends StatelessWidget {
  final String text;
  const _StatusLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 10,
        letterSpacing: 2.5,
        color: Color(0xFFAAAAAA),
        fontWeight: FontWeight.w500,
      ),
    );
  }
}

class _GradientButton extends StatelessWidget {
  final String label;
  final VoidCallback onPressed;
  const _GradientButton({required this.label, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(99),
          gradient: const LinearGradient(
            colors: [
              Color(0xFFA78BFA),
              Color(0xFFF472B6),
              Color(0xFFF87171),
            ],
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(99),
          onTap: onPressed,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                letterSpacing: 2,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
