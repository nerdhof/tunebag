import 'package:flutter/material.dart';
import 'package:flutter_zxing/scanner.dart';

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
  late final ScannerController _controller = ScannerController(
    formats: const {BarcodeFormat.qrCode},
  );
  bool _handling = false;
  String? _lastInvalid;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handling || !mounted) {
      return;
    }
    final raw = capture.barcode.text.trim();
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

  Widget _errorView(String message) {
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
  }

  String _messageFor(ScannerException error) {
    if (error is CameraPermissionException) {
      return 'Camera permission denied; paste locator + PIN instead';
    }
    if (error is CameraUnsupportedException) {
      return 'Camera plugin not linked — fully restart the app '
          '(hot reload is not enough)';
    }
    return error.message;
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
      body: BarcodeScanner(
        controller: _controller,
        onDetect: _onDetect,
        errorBuilder: (context, error) => _errorView(_messageFor(error)),
      ),
    );
  }
}
