import 'package:device_info_plus/device_info_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

/// The only place that asks for photo and file permissions.
class AppPermissions {
  AppPermissions._();

  static Future<bool>? _running;

  static Future<int> _sdk() async =>
      (await DeviceInfoPlugin().androidInfo).version.sdkInt;

  static Future<Permission> _photos() async =>
      await _sdk() >= 33 ? Permission.photos : Permission.storage;

  static Future<Permission> _files() async =>
      await _sdk() >= 30
          ? Permission.manageExternalStorage
          : Permission.storage;

  /// Silent checks. These never show a popup.
  static Future<bool> hasPhotos() async {
    final s = await (await _photos()).status;
    return s.isGranted || s.isLimited;
  }

  static Future<bool> hasFullPhotos() async => (await _photos()).isGranted;

  static Future<bool> hasFiles() async => (await _files()).isGranted;

  /// Asks for whatever is missing. True only if both are allowed.
  static Future<bool> ensure(BuildContext context) =>
      _running ??= _ensure(context).whenComplete(() => _running = null);

  static Future<bool> _ensure(BuildContext context) async {
    if (!await hasPhotos()) {
      final photos = await _photos();
      if (!context.mounted) return false;
      await _ask(
        context,
        photos,
        'Allow photos',
        'Needed to show new photos and screenshots, and to download images.',
      );
      if (!await hasPhotos()) return false;
    }
    if (!await hasFiles()) {
      final files = await _files();
      if (!context.mounted) return false;
      await _ask(
        context,
        files,
        'Allow all files access',
        'Needed to keep encrypted backups and restore them after reinstall.',
      );
      if (!await hasFiles()) return false;
    }
    return true;
  }

  static Future<void> _ask(
    BuildContext context,
    Permission permission,
    String title,
    String message,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder:
          (d) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('Not now'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('Allow'),
              ),
            ],
          ),
    );
    if (ok != true) return;

    final status = await permission.request();
    // Android stops showing its popup after repeated denial.
    if (status.isPermanentlyDenied) await openAppSettings();
  }
}
