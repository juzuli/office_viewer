package io.github.juzuli.office_viewer

import io.flutter.embedding.engine.plugins.FlutterPlugin

/**
 * Android side of office_viewer.
 *
 * An empty stub in 0.1.0-dev.1: documents render through Dart (and, for PDF,
 * the temporary pdfrx adapter). The PDF render backend (PdfRenderer behind a
 * Pigeon channel) arrives in a later phase; no channels are registered yet.
 */
class OfficeViewerPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        // Nothing to register yet.
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        // Nothing to release yet.
    }
}
