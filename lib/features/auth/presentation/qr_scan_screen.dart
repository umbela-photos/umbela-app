import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_theme.dart';
import '../../../core/providers.dart';
import '../../../core/security/pairing.dart';
import '../../../core/security/security_controller.dart';
import '../../../core/widgets/common.dart';

/// Scans the QR printed by `umbela-cli pair` and stores the pairing data.
class QrScanScreen extends ConsumerStatefulWidget {
  const QrScanScreen({super.key});

  @override
  ConsumerState<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends ConsumerState<QrScanScreen> {
  String? _error;
  bool _busy = false;

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_busy) return;
    final raw = capture.barcodes.map((b) => b.rawValue).whereType<String>();
    if (raw.isEmpty) return;
    _busy = true;
    try {
      final pairing = PairingData.parse(raw.first);
      if (ref.read(securityProvider).value?.hasServer(pairing) ?? false) {
        await _reject('already a profile');
        return;
      }
      // Valid QR: the landing page asks for the user and creates the profile.
      ref.read(pendingPairingProvider.notifier).set(pairing);
      if (mounted) context.pop();
    } on PairingFormatException catch (e) {
      await _reject(e.message);
    }
  }

  Future<void> _reject(String message) async {
    if (!mounted) return;
    setState(() => _error = message);
    await Future<void>.delayed(const Duration(seconds: 2));
    _busy = false;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.viewerBg,
      body: Stack(
        children: [
          MobileScanner(onDetect: _onDetect),
          const SafeArea(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.topLeft,
                child: RoundBackButton(),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 48,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(AppRadius.r22),
              ),
              child: Text(
                _error ?? 'Point at the QR code shown by "umbela-cli pair" on your server',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: _error == null ? AppColors.ink : AppColors.destructive,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
