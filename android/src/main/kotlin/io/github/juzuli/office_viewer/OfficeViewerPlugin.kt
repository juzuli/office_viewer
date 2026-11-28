package io.github.juzuli.office_viewer

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android side of office_viewer: registers the PDF render backend
 * ([PdfRendererBackend], `android.graphics.pdf.PdfRenderer`) on the Pigeon
 * channel defined in `pigeons/pdf_api.dart`.
 *
 * A tiny test-support channel (`office_viewer/test`) exposes the number of
 * temp files on disk so integration tests can check cleanup.
 */
class OfficeViewerPlugin : FlutterPlugin {
    private var backend: PdfRendererBackend? = null
    private var testChannel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        val b = PdfRendererBackend(context)
        backend = b
        PdfHostApi.setUp(binding.binaryMessenger, b)
        testChannel = MethodChannel(binding.binaryMessenger, "office_viewer/test").also {
            it.setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "tempFileCount" -> result.success(TempFiles.count(context))
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        PdfHostApi.setUp(binding.binaryMessenger, null)
        testChannel?.setMethodCallHandler(null)
        testChannel = null
        backend?.shutdown()
        backend = null
    }
}
