import 'dart:io';
import 'package:token_taker/top_snack.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:token_taker/receipttotal_calculate_sharehelper.dart';
import 'package:token_taker/saved_tokens.dart';
import 'package:token_taker/thermal_print_helper.dart';
import 'package:token_taker/vault.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/app_permissions.dart';

class ReceiptViewerScreen extends StatefulWidget {
  final List<File> files;
  final int initialIndex;
  final Future<void> Function(File file)? onShare;
  final bool isTrash;

  const ReceiptViewerScreen({
    super.key,
    required this.files,
    required this.initialIndex,
    this.onShare,
    this.isTrash = false,
  });

  @override
  State<ReceiptViewerScreen> createState() => _ReceiptViewerScreenState();
}

class _ReceiptViewerScreenState extends State<ReceiptViewerScreen> {
  static const double _panelHeight = 52;

  late PageController _pageController;
  late final List<File> _files;
  late final List<PhotoViewScaleStateController> _scaleControllers;

  late int _currentIndex;

  // Slide-up-to-share state.
  Offset? _downPos;
  bool _multiTouch = false;
  bool _verticalLocked = false;
  bool _wasVertical = false; // stays true until the next touch
  int _pointers = 0;
  double _dragY = 0;
  bool _dragging = false;

  bool _panelOpen = false;
  final Set<String> _shareSel = {};
  bool _printing = false;
  bool _downloading = false;
  bool _restoring = false;
  Map<String, ReceiptNumber> _numbers = {};

  String _titleText() {
    if (_files.isEmpty) return widget.isTrash ? 'Trash' : 'Token';
    final file = _files[_currentIndex];

    if (widget.isTrash) {
      final saved = _numbers[ReceiptTotals.nameOf(file)];
      return saved != null
          ? 'Trash ${saved.label}'
          : 'Trash ${_files.length - _currentIndex}/${_files.length}';
    }
    return 'Token ${ReceiptPosition.labelFor(file, _files, _numbers)}';
  }

  @override
  void initState() {
    super.initState();

    _files = List<File>.from(widget.files);
    _currentIndex = widget.initialIndex.clamp(0, _files.length - 1);
    _pageController = PageController(initialPage: _currentIndex);

    _scaleControllers = List.generate(
      _files.length,
      (_) => PhotoViewScaleStateController(),
    );
    _keepSameGroup();
  }

  ImageProvider _provider(File f) => ResizeImage(
    FileImage(f, scale: 0.01),
    width: 2400,
    height: 6000,
    policy: ResizeImagePolicy.fit,
  );

  void _precacheAround(int index) {
    for (final i in [index, index + 1, index - 1]) {
      if (i >= 0 && i < _files.length) {
        precacheImage(_provider(_files[i]), context, onError: (_, _) {});
      }
    }
  }

  /// Keeps only images of the same day and type as the opened one.
  Future<void> _keepSameGroup() async {
    final numbers = await ReceiptNumbers.loadAll();
    await TrHistory.load();
    if (!mounted || _files.isEmpty) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _precacheAround(_currentIndex);
    });

    _numbers = numbers; // needed by _isTR
    final current = _files[_currentIndex];
    final day = DateUtils.dateOnly(current.lastModifiedSync());
    final tr = _isTR(current);

    final group =
        _files
            .where(
              (f) =>
                  DateUtils.dateOnly(f.lastModifiedSync()) == day &&
                  _isTR(f) == tr,
            )
            .toList();

    if (group.length == _files.length) {
      setState(() {});
      return;
    }

    final oldController = _pageController;
    final extra = <PhotoViewScaleStateController>[];

    setState(() {
      while (_scaleControllers.length > group.length) {
        extra.add(_scaleControllers.removeLast());
      }
      _files
        ..clear()
        ..addAll(group);
      _currentIndex = _files.indexOf(current);
      _pageController = PageController(initialPage: _currentIndex);
      _shareSel.removeWhere((p) => !_files.any((f) => f.path == p));
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController.dispose();
      for (final controller in extra) {
        controller.dispose();
      }
    });
  }

  @override
  void dispose() {
    _pageController.dispose();

    for (final controller in _scaleControllers) {
      controller.dispose();
    }

    super.dispose();
  }

  bool get _isZoomed =>
      _files.isNotEmpty &&
      _scaleControllers[_currentIndex].scaleState !=
          PhotoViewScaleState.initial;

  void _onPointerDown(PointerDownEvent e) {
    _pointers++;
    if (_pointers == 1) {
      _downPos = e.position;
      _multiTouch = false;
      _verticalLocked = false;
      _wasVertical = false;
    } else {
      _multiTouch = true; // pinch zoom
    }
  }

  void _panelDragUpdate(DragUpdateDetails d) {
    if (_wasVertical) return;
    if (!_pageController.hasClients) return;
    final p = _pageController.position;
    p.jumpTo(
      (p.pixels - d.delta.dx).clamp(p.minScrollExtent, p.maxScrollExtent),
    );
  }

  void _panelDragEnd(DragEndDetails d) {
    if (_wasVertical) return;
    if (!_pageController.hasClients) return;

    final v = d.velocity.pixelsPerSecond.dx;
    int target;

    if (v < -300) {
      target = _currentIndex + 1;
    } else if (v > 300) {
      target = _currentIndex - 1;
    } else {
      target = (_pageController.page ?? _currentIndex.toDouble()).round();
    }

    target = target.clamp(0, _files.length - 1);

    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  Future<void> _handleShare() async {
    if (_files.isEmpty) return;

    if (_panelOpen) {
      await _shareSelected();
      return;
    }

    // Without sliding up, share only the current image.
    final currentFile = _files[_currentIndex];

    try {
      await ShareHelper.shareFiles([currentFile]);
    } catch (e) {
      if (!mounted) return;
      TopSnack.show(context, 'Unable to share image: $e');
    }
  }

  Future<void> _handleDownload() async {
    if (_downloading) return;
    if (!await AppPermissions.ensure(context) || !mounted) return;
    final selected = _files.where((f) => _shareSel.contains(f.path)).toList();
    if (selected.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: const Text('Download?'),
            content: Text('Download ${selected.length} selected image(s)?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Download'),
              ),
            ],
          ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _downloading = true);
    try {
      final r = await Vault.download(selected);
      if (!mounted) return;
      TopSnack.show(
        context,
        r.failed == 0
            ? 'Downloaded ${r.done} image(s).'
            : '${r.done} downloaded. ${r.failed} failed.',
      );
    } catch (e) {
      if (mounted) TopSnack.show(context, 'Could not download: $e');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _handlePrint({bool choosePrinter = false}) async {
    if (_files.isEmpty || _printing) return;

    final selected =
        _panelOpen
            ? _files.where((f) => _shareSel.contains(f.path)).toList()
            : [_files[_currentIndex]];
    if (selected.isEmpty) return;

    // Print by token number: 1 first, then 2, 3, and so on (oldest first).
    selected.sort(
      (a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()),
    );

    if (!ThermalPrinterService.isSupported) {
      TopSnack.show(context, 'Printing is available on Android only.');
      return;
    }

    setState(() => _printing = true);
    try {
      final btReady = await ThermalPrinterService.ensureBluetoothOn(
        context,
        notify: (m) {
          if (mounted) TopSnack.show(context, m);
        },
      );
      if (!btReady) return;

      var config = await ThermalPrinterService.loadConfig();
      if (config == null || choosePrinter) {
        if (!mounted) return;
        config = await ThermalPrinterService.pickPrinter(context);
        if (config == null) return;
      }

      await ThermalPrinterService.printFiles(selected, config);
      if (mounted) TopSnack.show(context, 'Printing successful.');
    } catch (e) {
      if (mounted) {
        TopSnack.show(
          context,
          'Could not print: ${e.toString().replaceFirst('Exception: ', '')}',
        );
      }
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if ((widget.onShare == null && !widget.isTrash) ||
        _pointers != 1 ||
        _multiTouch ||
        _downPos == null) {
      return;
    }

    // Don't allow vertical panel gestures while zoomed.
    if (_isZoomed) return;

    final d = e.position - _downPos!;

    if (!_verticalLocked) {
      final isCorrectDirection = _panelOpen ? d.dy > 8 : d.dy < -8;

      if (isCorrectDirection && d.dy.abs() > d.dx.abs()) {
        _verticalLocked = true;
        _wasVertical = true;
        // Cancel any sideways movement that already started.
        if (_pageController.hasClients) {
          _pageController.jumpToPage(_currentIndex);
        }
      } else {
        return;
      }
    }

    setState(() {
      _dragging = true;
      _dragY =
          _panelOpen
              ? (d.dy * 0.6).clamp(0.0, _panelHeight)
              : (d.dy * 0.6).clamp(-_panelHeight, 0.0);
    });
  }

  void _onPointerUp(PointerUpEvent e) {
    _pointers = (_pointers - 1).clamp(0, 10);
    if (_pointers != 0) return;

    final wasLocked = _verticalLocked;
    final wasPanelOpen = _panelOpen;

    final d = _downPos == null ? Offset.zero : e.position - _downPos!;

    _verticalLocked = false;
    _downPos = null;

    if (!wasLocked || _multiTouch) {
      if (_dragY != 0 || _dragging) {
        setState(() {
          _dragging = false;
          _dragY = 0;
        });
      }
      return;
    }

    setState(() {
      _dragging = false;
      _dragY = 0;
    });

    if (wasPanelOpen && d.dy > 100) {
      _closePanel();
    } else if (!wasPanelOpen && d.dy < -100) {
      _openPanel();
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointers = (_pointers - 1).clamp(0, 10);
    _downPos = null;
    _verticalLocked = false;
    if (_dragY != 0 || _dragging) {
      setState(() {
        _dragging = false;
        _dragY = 0;
      });
    }
  }

  void _setPanelOpen(bool open) {
    if (_panelOpen == open) return;

    setState(() {
      _panelOpen = open;

      if (open && _files.isNotEmpty) {
        _shareSel
          ..clear()
          ..add(_files[_currentIndex].path);
      }
    });
  }

  void _openPanel() {
    if (_files.isEmpty) return;
    _setPanelOpen(true);
  }

  void _closePanel() {
    _setPanelOpen(false);
  }

  void _toggleShareSel(File file) {
    setState(() {
      if (!_shareSel.remove(file.path)) _shareSel.add(file.path);
    });
  }

  int get _shareCount => _files.where((f) => _shareSel.contains(f.path)).length;

  bool _isTR(File f) =>
      DeviceImages.isDevice(f)
          ? TrHistory.wasOn(f.lastModifiedSync())
          : _numbers[ReceiptTotals.nameOf(f)]?.tr ?? false;

  /// All images of the same type (TR or FR/SR) as the one on screen.
  List<File> get _sameTypeFiles {
    final tr = _isTR(_files[_currentIndex]);
    return _files.where((f) => _isTR(f) == tr).toList();
  }

  bool get _isSameTypeSelected =>
      _sameTypeFiles.every((f) => _shareSel.contains(f.path));

  Future<void> _shareSelected() async {
    final files = _files.where((f) => _shareSel.contains(f.path)).toList();
    if (files.isEmpty) return;

    try {
      await ShareHelper.shareFiles(
        files,
        onNotice: (m) {
          if (mounted) TopSnack.show(context, m);
        },
      );
    } catch (e) {
      if (mounted) TopSnack.show(context, 'Unable to share receipts: $e');
    }

    if (mounted) _closePanel();
  }

  void _toggleCurrentImageSelection() {
    if (_files.isEmpty) return;

    _toggleShareSel(_files[_currentIndex]);
  }

  Future<void> _restore() async {
    if (_files.isEmpty || _restoring) return;

    // Panel open: restore all selected. Panel closed: only the current image.
    final selected =
        _panelOpen
            ? _files.where((f) => _shareSel.contains(f.path)).toList()
            : [_files[_currentIndex]];

    if (selected.isEmpty) return;

    final restoredPaths = <String>{};

    _restoring = true;
    for (final file in selected) {
      try {
        await ReceiptStorage.restore(file);
        restoredPaths.add(file.path);
      } catch (_) {
        // Keep failed files in the viewer.
      }
    }
    _restoring = false;

    if (!mounted) return;

    if (restoredPaths.isEmpty) {
      TopSnack.show(context, 'Could not restore.');
      return;
    }

    final oldIndex = _currentIndex;

    final indexesToRemove = <int>[];
    for (int i = 0; i < _files.length; i++) {
      if (restoredPaths.contains(_files[i].path)) {
        indexesToRemove.add(i);
      }
    }

    for (final index in indexesToRemove.reversed) {
      final controller = _scaleControllers.removeAt(index);
      _files.removeAt(index);

      WidgetsBinding.instance.addPostFrameCallback((_) {
        controller.dispose();
      });
    }

    _shareSel.removeWhere(restoredPaths.contains);

    TopSnack.show(context, 'Restored ${restoredPaths.length} receipt(s).');

    if (_files.isEmpty) {
      Navigator.pop(context, true);
      return;
    }

    final removedBeforeCurrent =
        indexesToRemove.where((i) => i < oldIndex).length;

    final newIndex = (oldIndex - removedBeforeCurrent).clamp(
      0,
      _files.length - 1,
    );

    final oldController = _pageController;

    setState(() {
      _currentIndex = newIndex;
      _panelOpen = false;
      _shareSel.clear();
      _dragY = 0;
      _dragging = false;
      _pageController = PageController(initialPage: newIndex);
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController.dispose();
    });
  }

  Future<void> _handleDeleteSelected() async {
    if (_files.isEmpty) return;

    final selectedFiles =
        _panelOpen
            ? _files.where((f) => _shareSel.contains(f.path)).toList()
            : [_files[_currentIndex]];

    if (selectedFiles.isEmpty) return;

    final permanently = widget.isTrash;

    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Text(permanently ? 'Delete permanently?' : 'Move to Trash?'),
            content: Text(
              permanently
                  ? 'Delete ${selectedFiles.length} selected receipt(s) forever? This cannot be undone.'
                  : 'Move ${selectedFiles.length} selected receipt(s) to Trash?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: Text(permanently ? 'Delete forever' : 'Move to Trash'),
              ),
            ],
          ),
    );

    if (confirmed != true || !mounted) return;

    final removedPaths = <String>{};

    for (final file in selectedFiles) {
      try {
        if (permanently) {
          await ReceiptStorage.deleteForever(file);
        } else {
          await ReceiptStorage.moveToTrash(file);
        }
        removedPaths.add(file.path);
      } catch (_) {
        // Keep failed files in the viewer.
      }
    }

    if (!mounted) return;

    if (removedPaths.isEmpty) {
      TopSnack.show(context, 'Could not delete receipts.');
      return;
    }

    final oldIndex = _currentIndex;

    final indexesToRemove = <int>[];
    for (int i = 0; i < _files.length; i++) {
      if (removedPaths.contains(_files[i].path)) {
        indexesToRemove.add(i);
      }
    }

    for (final index in indexesToRemove.reversed) {
      final controller = _scaleControllers.removeAt(index);
      _files.removeAt(index);

      WidgetsBinding.instance.addPostFrameCallback((_) {
        controller.dispose();
      });
    }

    _shareSel.removeWhere(removedPaths.contains);

    if (_files.isEmpty) {
      Navigator.pop(context, true);
      return;
    }

    final removedBeforeCurrent =
        indexesToRemove.where((i) => i < oldIndex).length;

    final newIndex = (oldIndex - removedBeforeCurrent).clamp(
      0,
      _files.length - 1,
    );

    setState(() {
      _currentIndex = newIndex;
      _panelOpen = false;
      _shareSel.clear();
      _dragY = 0;
      _dragging = false;
    });

    final oldController = _pageController;
    _pageController = PageController(initialPage: newIndex);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController.dispose();
    });

    TopSnack.show(
      context,
      permanently
          ? 'Deleted ${removedPaths.length} receipt(s) permanently.'
          : 'Moved ${removedPaths.length} receipt(s) to Trash.',
    );
  }

  Widget _bottomButton({
    required VoidCallback onPressed,
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
        ),
      ),
    );
  }

  Widget _buildSharePanel() {
    if (_files.isEmpty) return const SizedBox.shrink();

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: _panelDragUpdate,
      onHorizontalDragEnd: _panelDragEnd,
      child: Material(
        elevation: 12,
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Left: Delete
              IconButton(
                tooltip: widget.isTrash ? 'Delete forever' : 'Delete',
                icon: Icon(
                  widget.isTrash ? Icons.delete_forever : Icons.delete,
                ),
                color: Colors.red,
                onPressed: _shareCount == 0 ? null : _handleDeleteSelected,
              ),

              // Middle: Download (not in Trash)
              if (widget.isTrash)
                const SizedBox(width: 48)
              else
                IconButton(
                  tooltip: 'Download',
                  icon: const Icon(Icons.download),
                  onPressed:
                      _shareCount == 0 || _downloading ? null : _handleDownload,
                ),

              // Right: Select all
              IconButton(
                tooltip: _isSameTypeSelected ? 'Clear' : 'Select all',
                icon: Icon(
                  _isSameTypeSelected ? Icons.deselect : Icons.select_all,
                ),
                onPressed: () {
                  setState(() {
                    if (_isSameTypeSelected) {
                      _shareSel.clear();
                    } else {
                      final paths = _sameTypeFiles.map((f) => f.path).toList();
                      _shareSel
                        ..clear()
                        ..addAll(paths);
                    }
                  });
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_panelOpen) {
            _closePanel();
          } else {
            Navigator.pop(context, _files[_currentIndex].path);
          }
        },
        child: Scaffold(
          backgroundColor:
              widget.isTrash
                  ? const Color(0xFFA0A77A)
                  : const Color(0xFFE5E5EA),
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            foregroundColor: Colors.grey.shade800,
            title: Text(_panelOpen ? '$_shareCount selected' : _titleText()),
            actions: [
              // Print always stays at the top-right corner.
              if (!widget.isTrash)
                _printing
                    ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                    : IconButton(
                      tooltip: 'Print',
                      icon: const Icon(Icons.print),
                      onPressed: _handlePrint,
                    ),
            ],
          ),
          body: Stack(
            children: [
              AnimatedPadding(
                duration:
                    _dragging
                        ? Duration.zero
                        : const Duration(milliseconds: 300),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.only(
                  bottom: _panelOpen ? _panelHeight - _dragY : -_dragY,
                ),
                child: Stack(
                  children: [
                    Listener(
                      onPointerUp: (e) {
                        final start = _downPos;
                        if (_panelOpen &&
                            !_multiTouch && // not a pinch
                            !_verticalLocked && // not a slide
                            start != null &&
                            (e.position - start).distance < 10) {
                          _toggleCurrentImageSelection();
                        }
                      },
                      child: PhotoViewGallery.builder(
                        key: ObjectKey(_pageController),
                        itemCount: _files.length,
                        pageController: _pageController,
                        gaplessPlayback: true,
                        backgroundDecoration: BoxDecoration(
                          color:
                              widget.isTrash
                                  ? const Color(0xFFA0A77A)
                                  : const Color(0xFFE5E5EA),
                        ),
                        scrollPhysics:
                            _verticalLocked
                                ? const NeverScrollableScrollPhysics()
                                : const PageScrollPhysics(),
                        onPageChanged: (index) {
                          setState(() {
                            _currentIndex = index;
                          });
                          _precacheAround(index);
                        },
                        builder: (context, index) {
                          final file = _files[index];
                          final selected = _shareSel.contains(file.path);

                          return PhotoViewGalleryPageOptions.customChild(
                            gestureDetectorBehavior:
                                HitTestBehavior.translucent,
                            initialScale: PhotoViewComputedScale.contained,
                            minScale: PhotoViewComputedScale.contained,
                            maxScale: PhotoViewComputedScale.covered * 5,
                            scaleStateController: _scaleControllers[index],
                            scaleStateCycle:
                                (state) => state, // double tap does nothing
                            child: Center(
                              // The Stack is exactly as big as the image.
                              child: Stack(
                                children: [
                                  Image(
                                    image: _provider(file),
                                    gaplessPlayback: true,
                                    filterQuality: FilterQuality.medium,
                                    errorBuilder:
                                        (_, _, _) => const Icon(
                                          Icons.broken_image,
                                          size: 60,
                                        ),
                                  ),
                                  if (_panelOpen)
                                    Positioned(
                                      right: 0,
                                      bottom: 0,
                                      child: Container(
                                        width: 32,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color:
                                              selected
                                                  ? Colors.blue
                                                  : Colors.black45,
                                          border: Border.all(
                                            color: Colors.white,
                                            width: 1.5,
                                          ),
                                        ),
                                        child: Icon(
                                          selected ? Icons.check : Icons.add,
                                          color: Colors.white,
                                          size: 19,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ), // PhotoViewGallery
                    ), // Listener
                  ],
                ),
              ),
              if (widget.onShare != null || widget.isTrash)
                AnimatedPositioned(
                  duration:
                      _dragging
                          ? Duration.zero
                          : const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  left: 0,
                  right: 0,
                  bottom: (_panelOpen ? 0 : -(_panelHeight + 30)) - _dragY,
                  height: _panelHeight,
                  child: _buildSharePanel(),
                ),
            ],
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child:
                  widget.isTrash
                      ? _bottomButton(
                        onPressed: _restore,
                        icon: Icons.restore,
                        label: 'Restore (${_panelOpen ? _shareCount : 1})',
                        color: Colors.blue,
                      )
                      : widget.onShare != null
                      ? _bottomButton(
                        onPressed: _handleShare,
                        icon: Icons.share,
                        label: 'Share (${_panelOpen ? _shareCount : 1})',
                        color: const Color(0xFF25D366),
                      )
                      : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}
