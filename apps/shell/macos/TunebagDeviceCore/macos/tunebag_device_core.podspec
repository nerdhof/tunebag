#
# TunebagDeviceCore — links embedded/bundled CPython for device_shell_host bridge.
#
Pod::Spec.new do |s|
  s.name             = 'tunebag_device_core'
  s.version          = '0.1.0'
  s.summary          = 'Tunebag Device core MethodChannel + CPython embed'
  s.homepage         = 'https://github.com/tunebag/tunebag'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'Tunebag' => 'dev@tunebag.local' }
  s.source           = { :path => '.' }
  s.osx.deployment_target = '11.0'
  s.swift_version    = '5.0'

  s.source_files = 'Classes/**/*.{h,m,mm,swift}'
  s.public_header_files = 'Classes/PythonEmbed.h'
  s.dependency 'FlutterMacOS'

  python_framework = ENV['TUNEBAG_PYTHON_FRAMEWORK'] ||
                     `brew --prefix python@3.12 2>/dev/null`.strip + '/Frameworks/Python.framework'
  python_framework = File.expand_path(python_framework)

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'FRAMEWORK_SEARCH_PATHS' => "$(inherited) \"#{File.dirname(python_framework)}\"",
    'OTHER_LDFLAGS' => '$(inherited) -framework Python',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'OTHER_CFLAGS' => '$(inherited) -Wno-deprecated-declarations',
  }
  s.user_target_xcconfig = { 'OTHER_LDFLAGS' => '$(inherited) -framework Python' }
end