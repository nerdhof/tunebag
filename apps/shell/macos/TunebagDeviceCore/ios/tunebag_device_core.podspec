#
# TunebagDeviceCore — links TunebagCore.xcframework (Rust) for iOS.
#
Pod::Spec.new do |s|
  s.name             = 'tunebag_device_core'
  s.version          = '0.1.0'
  s.summary          = 'Tunebag Device core MethodChannel (TunebagCore xcframework)'
  s.homepage         = 'https://github.com/tunebag/tunebag'
  s.license          = { :type => 'GPL-3.0-or-later' }
  s.author           = { 'Tunebag' => 'dev@tunebag.local' }
  s.source           = { :path => '.' }
  s.platform         = :ios, '13.0'
  s.swift_version    = '5.0'

  s.source_files = 'Classes/**/*.{h,c,m,mm,swift}'
  s.public_header_files = 'Classes/TunebagCoreEmbed.h'
  s.dependency 'Flutter'

  # Staged by scripts/bundle_tunebag_core_ios.sh (gitignored like Android jniLibs).
  xcframework = File.join(__dir__, 'Frameworks', 'TunebagCore.xcframework')
  if File.directory?(xcframework)
    s.vendored_frameworks = 'Frameworks/TunebagCore.xcframework'
    s.static_framework = true
  end

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'OTHER_LDFLAGS' => '$(inherited)',
    'CLANG_ALLOW_NON_MODULAR_INCLUDES_IN_FRAMEWORK_MODULES' => 'YES',
  }
  s.user_target_xcconfig = {
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
  }
end
