import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:office_viewer/office_viewer.dart';

import 'leafpane_theme.dart';

// No engine registration: office_viewer ships PDF and Office engines and
// registers them on first use. The password prompt, loading and error states
// are built in too.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OfficeViewerExampleApp());
}

class OfficeViewerExampleApp extends StatelessWidget {
  const OfficeViewerExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Leafpane',
      debugShowCheckedModeBanner: false,
      theme: leafpaneTheme(),
      home: const ViewerPage(),
    );
  }
}

enum _SampleDoc { docx, largeSheet, deck, pdf, doc, xls, ppt }

class ViewerPage extends StatefulWidget {
  const ViewerPage({super.key});

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  late final OfficeDocumentController _controller;
  _SampleDoc _doc = _SampleDoc.docx;
  String? _pickedFileName;

  @override
  void initState() {
    super.initState();
    _controller = OfficeDocumentController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_openSelected());
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _fileNameFor(_SampleDoc doc) => switch (doc) {
    _SampleDoc.docx => 'sample.docx',
    _SampleDoc.largeSheet => 'large_sheet.xlsx',
    _SampleDoc.deck => 'sample_deck.pptx',
    _SampleDoc.pdf => 'sample.pdf',
    _SampleDoc.doc => 'sample.doc',
    _SampleDoc.xls => 'sample.xls',
    _SampleDoc.ppt => 'sample.ppt',
  };

  String _labelFor(_SampleDoc doc) => switch (doc) {
    _SampleDoc.docx => 'Word',
    _SampleDoc.largeSheet => 'Excel',
    _SampleDoc.deck => 'PowerPoint',
    _SampleDoc.pdf => 'PDF',
    _SampleDoc.doc => 'DOC',
    _SampleDoc.xls => 'XLS',
    _SampleDoc.ppt => 'PPT',
  };

  String get _displayName => _pickedFileName ?? _fileNameFor(_doc);

  Future<void> _openSelected() async {
    setState(() => _pickedFileName = null);
    final name = _fileNameFor(_doc);
    final bytes = Uint8List.sublistView(await rootBundle.load('assets/$name'));
    // Passwords, errors and retries are handled by the view and controller.
    await _controller.load(DocumentSource.bytes(bytes, fileName: name));
  }

  Future<void> _pickAndOpen() async {
    // The picker offers exactly what the registry can open.
    final extensions = OfficeEngineRegistry.instance.supportedExtensions;
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: extensions,
      dialogTitle: 'Choose a file to view',
    );
    if (file == null) return;
    setState(() => _pickedFileName = file.name);
    await _controller.load(
      DocumentSource.bytes(await file.readAsBytes(), fileName: file.name),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: LeafpaneColors.surface,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Leafpane',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
            ),
            Text(
              _displayName,
              style: theme.textTheme.bodySmall?.copyWith(
                color: LeafpaneColors.inkMuted,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          ValueListenableBuilder<OfficeLoadStatus>(
            valueListenable: _controller.statusListenable,
            builder: (context, status, _) => IconButton(
              tooltip: 'Open file',
              onPressed: status is LoadLoading ? null : _pickAndOpen,
              icon: const Icon(Icons.upload_file_outlined),
            ),
          ),
          _ZoomControls(controller: _controller),
        ],
      ),
      body: Column(
        children: [
          _Toolbar(
            doc: _doc,
            picked: _pickedFileName != null,
            onDocChanged: (d) {
              setState(() => _doc = d);
              _openSelected();
            },
            labelFor: _labelFor,
          ),
          Expanded(
            child: ColoredBox(
              color: LeafpaneColors.canvas,
              child: OfficeDocumentView(
                controller: _controller,
                errorBuilder: (context, error, retry) =>
                    _ErrorCard(error: error, onRetry: retry),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: _PartBar(controller: _controller),
    );
  }
}

class _ZoomControls extends StatelessWidget {
  const _ZoomControls({required this.controller});
  final OfficeDocumentController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        controller.zoomListenable,
        controller.statusListenable,
      ]),
      builder: (context, _) {
        final ready = controller.status is LoadReady;
        final zoom = controller.zoomListenable.value;
        return Row(
          children: [
            IconButton(
              tooltip: 'Zoom out',
              onPressed: ready && zoom.canZoomOut ? controller.zoomOut : null,
              icon: const Icon(Icons.zoom_out),
            ),
            SizedBox(
              width: 48,
              child: Tooltip(
                message: 'Fit width',
                child: InkWell(
                  onTap: ready ? controller.fitWidth : null,
                  child: Text(
                    '${zoom.percent.round()}%',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Zoom in',
              onPressed: ready && zoom.canZoomIn ? controller.zoomIn : null,
              icon: const Icon(Icons.zoom_in),
            ),
          ],
        );
      },
    );
  }
}

class _PartBar extends StatelessWidget {
  const _PartBar({required this.controller});
  final OfficeDocumentController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        controller.partsListenable,
        controller.currentPartListenable,
        controller.statusListenable,
      ]),
      builder: (context, _) {
        final parts = controller.parts;
        if (controller.status is! LoadReady || parts.length <= 1) {
          return const SizedBox.shrink();
        }
        final current = controller.currentPart.clamp(0, parts.length - 1);
        return Material(
          elevation: 2,
          color: LeafpaneColors.surfaceCard,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Previous',
                    onPressed: controller.hasPrevious
                        ? controller.previousPart
                        : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  IconButton(
                    tooltip: 'Next',
                    onPressed: controller.hasNext ? controller.nextPart : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${current + 1} of ${parts.length}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: LeafpaneColors.inkMuted,
                    ),
                  ),
                  const Spacer(),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<int>(
                      value: current,
                      items: [
                        for (final p in parts)
                          DropdownMenuItem(
                            value: p.index,
                            child: Text(
                              p.name ?? p.label ?? 'Page ${p.index + 1}',
                            ),
                          ),
                      ],
                      onChanged: (i) {
                        if (i != null) controller.goToPart(i);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.doc,
    required this.picked,
    required this.onDocChanged,
    required this.labelFor,
  });

  final _SampleDoc doc;
  final bool picked;
  final ValueChanged<_SampleDoc> onDocChanged;
  final String Function(_SampleDoc) labelFor;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: LeafpaneColors.surfaceCard,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<_SampleDoc>(
            emptySelectionAllowed: true,
            showSelectedIcon: false,
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            segments: [
              for (final d in _SampleDoc.values)
                ButtonSegment(value: d, label: Text(labelFor(d))),
            ],
            selected: picked ? <_SampleDoc>{} : {doc},
            onSelectionChanged: (s) {
              if (s.isNotEmpty) onDocChanged(s.first);
            },
          ),
        ),
      ),
    );
  }
}

/// Errors, styled. An unsupported format reads as "not available yet" (the
/// legacy DOC/XLS/PPT readers are still being written), not as a failure.
class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.error, required this.onRetry});

  final OfficeError error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unsupported = error is UnsupportedFormatError;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Card(
          color: LeafpaneColors.surfaceCard,
          margin: const EdgeInsets.all(24),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  unsupported
                      ? Icons.hourglass_empty_outlined
                      : Icons.error_outline,
                  size: 36,
                  color: unsupported
                      ? LeafpaneColors.inkMuted
                      : theme.colorScheme.error,
                ),
                const SizedBox(height: 12),
                Text(
                  unsupported ? 'Not available yet' : 'Couldn’t open this file',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  error.message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: LeafpaneColors.inkMuted,
                  ),
                ),
                if (!unsupported) ...[
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: onRetry,
                    child: const Text('Try again'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
