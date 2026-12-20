import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'pair_offer.dart';

/// Full-screen camera QR scan for an ephemeral pairing offer.
///
/// Pops with [EphemeralPairOffer] on a valid decode; pops `null` on Cancel.
class PairScanPage extends StatefulWidget {
  const PairScanPage({super.key});

  @override
  State<PairScanPage> createState() => _PairScanPageState();
}

class _PairScanPageState extends State<PairScanPage> {
  late final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.normal,
    autoStart: false,
  );
  bool _handling = false;
  String? _lastInvalid;
  String? _startError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startScanner());
  }

  Future<void> _startScanner() async {
    try {
      await _controller.start();
    } on MissingPluginException {
      if (!mounted) {
        return;
      }
      setState(() {
        _startError =
            'Camera plugin not linked — fully restart the app (hot reload is not enough)';
      });
    } on MobileScannerException catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _startError = switch (e.errorCode) {
          MobileScannerErrorCode.permissionDenied =>
            'Camera permission denied; paste locator + PIN instead',
          _ => e.errorDetails?.message ?? e.errorCode.name,
        };
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _startError = e.toString();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handling || !mounted) {
      return;
    }
    final raw = capture.barcodes
        .map((b) => b.rawValue)
        .whereType<String>()
        .firstWhere((v) => v.isNotEmpty, orElse: () => '');
    if (raw.isEmpty) {
      return;
    }
    final offer = tryParseEphemeralPairOffer(raw);
    if (offer == null) {
      if (_lastInvalid != raw) {
        _lastInvalid = raw;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Scanned QR is not an ephemeral pairing offer'),
          ),
        );
      }
      return;
    }
    _handling = true;
    Navigator.of(context).pop(offer);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan pairing QR'),
        leading: IconButton(
          key: const Key('peers-scan-cancel'),
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: _startError != null
          ? ColoredBox(
              color: Colors.black,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _startError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ),
            )
          : MobileScanner(
              controller: _controller,
              onDetect: _onDetect,
              errorBuilder: (context, error) {
                final message = switch (error.errorCode) {
                  MobileScannerErrorCode.permissionDenied =>
                    'Camera permission denied; paste locator + PIN instead',
                  _ => error.errorDetails?.message ?? error.errorCode.name,
                };
                return ColoredBox(
                  color: Colors.black,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        message,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}
