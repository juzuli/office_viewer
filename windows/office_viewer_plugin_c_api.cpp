#include "include/office_viewer/office_viewer_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "office_viewer_plugin.h"

void OfficeViewerPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  office_viewer::OfficeViewerPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
