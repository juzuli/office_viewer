#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint office_viewer.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'office_viewer'
  s.version          = '0.1.0-dev.1'
  s.summary          = 'View PDF and Office documents in Flutter.'
  s.description      = <<-DESC
Apple side (iOS and macOS) of the office_viewer Flutter plugin. No third-party frameworks.
                       DESC
  s.homepage         = 'https://github.com/juzuli/office_viewer'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'office_viewer' => 'https://github.com/juzuli/office_viewer/issues' }
  s.source           = { :path => '.' }
  s.source_files     = 'office_viewer/Sources/office_viewer/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '10.15'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'
  s.resource_bundles = {'office_viewer_privacy' => ['office_viewer/Sources/office_viewer/PrivacyInfo.xcprivacy']}
end
