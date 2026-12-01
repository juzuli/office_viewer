import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:office_viewer/office_viewer.dart';

// No engine registration: `office_viewer` ships its engines and registers
// them on first use. Add custom engines with
// `OfficeEngineRegistry.instance.register(MyEngine())` if you need to.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: ViewerExamplePage(),
    );
  }
}

enum _Sample {
  pdf('sample.pdf', 'PDF'),
  docx('sample.docx', 'DOCX'),
  xlsx('large_sheet.xlsx', 'XLSX'),
  pptx('sample_deck.pptx', 'PPTX'),
  doc('sample.doc', 'DOC'),
  xls('sample.xls', 'XLS'),
  ppt('sample.ppt', 'PPT');

  const _Sample(this.asset, this.label);
  final String asset;
  final String label;
}

class ViewerExamplePage extends StatefulWidget {
  const ViewerExamplePage({super.key});

  @override
  State<ViewerExamplePage> createState() => _ViewerExamplePageState();
}

class _ViewerExamplePageState extends State<ViewerExamplePage> {
  late final OfficeDocumentController _controller = OfficeDocumentController();
  _Sample _sample = _Sample.pdf;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final data = await rootBundle.load('assets/${_sample.asset}');
    await _controller.load(
      DocumentSource.bytes(data.buffer.asUint8List(), fileName: _sample.asset),
    );
  }

  Future<void> _select(_Sample sample) async {
    if (sample == _sample) return;
    setState(() => _sample = sample);
    await _open();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('office_viewer example'),
        actions: [
          PopupMenuButton<_Sample>(
            initialValue: _sample,
            onSelected: _select,
            itemBuilder: (context) => [
              for (final s in _Sample.values)
                PopupMenuItem(value: s, child: Text(s.label)),
            ],
          ),
        ],
      ),
      // Loading, errors (with retry) and the password prompt are built in.
      body: OfficeDocumentView(controller: _controller),
    );
  }
}
