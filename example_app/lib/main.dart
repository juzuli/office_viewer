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

enum _SampleDoc {
  features,
  docx,
  docxChart,
  largeSheet,
  deck,
  pdf,
  locked,
  doc,
  xls,
  ppt,
  odt,
  csv,
  txt,
}

class ViewerPage extends StatefulWidget {
  const ViewerPage({super.key});

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  late final OfficeDocumentController _controller;
  _SampleDoc _doc = _SampleDoc.docx;
  String? _pickedFileName;
  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();
  bool _searchOpen = false;
  bool _thumbsOpen = false;

  // One view per controller: a key keeps the view (and its state) alive when
  // the layout around it changes (the thumbnails panel opening and closing).
  final GlobalKey _viewKey = GlobalKey(debugLabel: 'document view');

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
    _SampleDoc.features => 'sample_features.docx',
    _SampleDoc.docx => 'sample.docx',
    _SampleDoc.docxChart => 'sample_chart.docx',
    _SampleDoc.largeSheet => 'large_sheet.xlsx',
    _SampleDoc.deck => 'sample_deck.pptx',
    _SampleDoc.pdf => 'sample.pdf',
    _SampleDoc.locked => 'sample_encrypted.pdf',
    _SampleDoc.doc => 'sample.doc',
    _SampleDoc.xls => 'sample.xls',
    _SampleDoc.ppt => 'sample.ppt',
    _SampleDoc.odt => 'sample.odt',
    _SampleDoc.csv => 'sample.csv',
    _SampleDoc.txt => 'sample.txt',
  };

  String _labelFor(_SampleDoc doc) => switch (doc) {
    _SampleDoc.features => 'Features',
    _SampleDoc.docx => 'Word',
    _SampleDoc.docxChart => 'Word + chart',
    _SampleDoc.largeSheet => 'Excel',
    _SampleDoc.deck => 'PowerPoint',
    _SampleDoc.pdf => 'PDF',
    _SampleDoc.locked => 'Locked PDF',
    _SampleDoc.doc => 'DOC',
    _SampleDoc.xls => 'XLS',
    _SampleDoc.ppt => 'PPT',
    _SampleDoc.odt => 'ODT',
    _SampleDoc.csv => 'CSV',
    _SampleDoc.txt => 'TXT',
  };

  String get _displayName =>
      _pickedFileName ??
      (_doc == _SampleDoc.locked
          ? '${_fileNameFor(_doc)} (password: open-sesame)'
          : _fileNameFor(_doc));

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

  void _toast(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
      );
  }

  // The viewer never opens addresses itself: it hands the host those with a
  // safe scheme (http, https, mailto, tel). A real app would call url_launcher
  // here; the example only says what would open.
  void _onExternalLink(Uri uri) => _toast('Would open $uri');

  void _onCopied(String text) =>
      _toast('Copied ${text.length} character${text.length == 1 ? '' : 's'}');

  void _toggleSearch() => setState(() => _searchOpen = !_searchOpen);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Phones: the zoom group moves to the bottom bar so the title fits.
    final compact = MediaQuery.sizeOf(context).width < 600;
    return Scaffold(
      key: _scaffold,
      backgroundColor: LeafpaneColors.surface,
      drawer: Drawer(
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text('Contents', style: theme.textTheme.titleMedium),
              ),
              Expanded(
                child: OfficeOutlineView(
                  controller: _controller,
                  onSelected: (_) => _scaffold.currentState?.closeDrawer(),
                ),
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Contents',
          icon: const Icon(Icons.format_list_bulleted),
          onPressed: () => _scaffold.currentState?.openDrawer(),
        ),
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
          IconButton(
            tooltip: 'Search',
            isSelected: _searchOpen,
            onPressed: _toggleSearch,
            icon: const Icon(Icons.search),
          ),
          IconButton(
            tooltip: 'Thumbnails',
            isSelected: _thumbsOpen,
            onPressed: () => setState(() => _thumbsOpen = !_thumbsOpen),
            icon: const Icon(Icons.view_sidebar_outlined),
          ),
          ValueListenableBuilder<OfficeLoadStatus>(
            valueListenable: _controller.statusListenable,
            builder: (context, status, _) => IconButton(
              tooltip: 'Open file',
              onPressed: status is LoadLoading ? null : _pickAndOpen,
              icon: const Icon(Icons.upload_file_outlined),
            ),
          ),
          if (!compact) _ZoomControls(controller: _controller),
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
          if (_searchOpen)
            Material(
              color: LeafpaneColors.surfaceCard,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: OfficeSearchBar(
                  controller: _controller,
                  onClose: () => setState(() => _searchOpen = false),
                ),
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 720;
                final view = OfficeDocumentView(
                  key: _viewKey,
                  controller: _controller,
                  backgroundColor: LeafpaneColors.canvas,
                  autofocus: true,
                  // Ctrl/Cmd+F opens the search bar.
                  onFindRequested: () => setState(() => _searchOpen = true),
                  onExternalLink: _onExternalLink,
                  onCopied: _onCopied,
                  errorBuilder: (context, error, retry) =>
                      _ErrorCard(error: error, onRetry: retry),
                );
                if (!_thumbsOpen) return view;
                if (wide) {
                  return Row(
                    children: [
                      SizedBox(
                        width: 132,
                        child: ColoredBox(
                          color: LeafpaneColors.surfaceCard,
                          child: OfficeThumbnailStrip(controller: _controller),
                        ),
                      ),
                      Expanded(child: view),
                    ],
                  );
                }
                return Column(
                  children: [
                    Expanded(child: view),
                    SizedBox(
                      height: 128,
                      child: ColoredBox(
                        color: LeafpaneColors.surfaceCard,
                        child: OfficeThumbnailStrip(
                          controller: _controller,
                          axis: Axis.horizontal,
                          thumbnailWidth: 72,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
      bottomNavigationBar: _PartBar(
        controller: _controller,
        zoomControls: compact ? _ZoomControls(controller: _controller) : null,
      ),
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
  const _PartBar({required this.controller, this.zoomControls});
  final OfficeDocumentController controller;

  /// On narrow screens the zoom group lives here instead of the app bar, so
  /// the title stays readable; the bar then shows even for one-part files.
  final Widget? zoomControls;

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
        final multiPart = parts.length > 1;
        if (controller.status is! LoadReady ||
            (!multiPart && zoomControls == null)) {
          return const SizedBox.shrink();
        }
        final current = controller.currentPart.clamp(0, parts.length - 1);
        final compact = zoomControls != null;
        final muted = theme.textTheme.bodyMedium?.copyWith(
          color: LeafpaneColors.inkMuted,
        );
        final picker = DropdownButtonHideUnderline(
          child: DropdownButton<int>(
            isExpanded: compact,
            value: current,
            // On phones the closed picker doubles as the "3 of 12" readout.
            selectedItemBuilder: compact
                ? (context) => [
                    for (final p in parts)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          [
                            '${p.index + 1} of ${parts.length}',
                            // Sheet names say something; "Slide 3" does not.
                            if (p.kind == PartKind.sheet && p.name != null)
                              p.name!,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: muted,
                        ),
                      ),
                  ]
                : null,
            items: [
              for (final p in parts)
                DropdownMenuItem(
                  value: p.index,
                  child: Text(
                    p.name ?? p.label ?? 'Page ${p.index + 1}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (i) {
              if (i != null) controller.goToPart(i);
            },
          ),
        );
        return Material(
          elevation: 2,
          color: LeafpaneColors.surfaceCard,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  if (multiPart) ...[
                    IconButton(
                      tooltip: 'Previous',
                      onPressed: controller.hasPrevious
                          ? controller.previousPart
                          : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                    IconButton(
                      tooltip: 'Next',
                      onPressed: controller.hasNext
                          ? controller.nextPart
                          : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                    if (compact)
                      Expanded(child: picker)
                    else ...[
                      const SizedBox(width: 8),
                      Text('${current + 1} of ${parts.length}', style: muted),
                      const Spacer(),
                      Flexible(child: picker),
                    ],
                  ] else
                    const Spacer(),
                  if (compact) zoomControls!,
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

/// Errors, styled; the view builds the retry callback.
class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.error, required this.onRetry});

  final OfficeError error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                  Icons.error_outline,
                  size: 36,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 12),
                Text(
                  'Couldn’t open this file',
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
                const SizedBox(height: 12),
                TextButton(onPressed: onRetry, child: const Text('Try again')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
