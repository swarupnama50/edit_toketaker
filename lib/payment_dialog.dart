import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

class PaymentDialog extends StatefulWidget {
  const PaymentDialog({super.key});

  /// Call this from the menu: PaymentDialog.show(context);
  /// Now opens a full screen instead of a dialog.
  static Future<void> show(BuildContext context) {
    return Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const PaymentDialog()));
  }

  @override
  State<PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<PaymentDialog> {
  static const String _upiId = '6033037225@okbizaxis';
  static const String _phone = '6033037225';

  static const String _qrAsset = 'assets/my_qr.png';

  static const Color _primary = Color(0xFF2878D0);
  static const Color _border = Color(0xFFD5D9E0);

  String? _status;
  bool _isError = false;

  void _setStatus(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = text;
      _isError = error;
    });
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    _setStatus('$label copied');
  }

  Widget _infoTile({
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onCopy,
  }) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(top: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: _border),
      ),
      child: ListTile(
        leading: Icon(icon, color: _primary),
        title: Text(title),
        subtitle: Text(
          value,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.black87,
          ),
        ),
        trailing: IconButton(
          tooltip: 'Copy',
          icon: const Icon(Icons.copy, size: 22),
          onPressed: onCopy,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Make the QR as large as the screen allows (max 380).
    final screenWidth = MediaQuery.of(context).size.width;
    final qrSize = (screenWidth - 32 - 24).clamp(200.0, 380.0);

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: _primary),
        title: const Row(
          children: [
            Icon(Icons.payment_outlined, color: _primary),
            SizedBox(width: 8),
            Text('Payment'),
          ],
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              const Text(
                'Scan to pay',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: _border),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Image.asset(
                  _qrAsset,
                  width: qrSize,
                  height: qrSize,
                  fit: BoxFit.contain,
                  errorBuilder:
                      (_, _, _) => SizedBox(
                        width: qrSize,
                        height: qrSize,
                        child: const Center(child: Text('QR image not found')),
                      ),
                ),
              ),

              const SizedBox(height: 6),
              _infoTile(
                icon: Icons.account_balance_outlined,
                title: 'UPI ID',
                value: _upiId,
                onCopy: () => _copy(_upiId, 'UPI ID'),
              ),
              _infoTile(
                icon: Icons.phone_outlined,
                title: 'Phone number',
                value: _phone,
                onCopy: () => _copy(_phone, 'Number'),
              ),
              if (_status != null) ...[
                const SizedBox(height: 14),
                Text(
                  _status!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: _isError ? Colors.red : Colors.green.shade700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
