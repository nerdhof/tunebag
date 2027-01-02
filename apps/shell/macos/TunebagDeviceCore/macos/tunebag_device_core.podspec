#
# TunebagDeviceCore — links libtunebag_core (Rust) via TUNEBAG_CORE_LIB.
#
Pod::Spec.new do |s|
  s.name             = 'tunebag_device_core'
  s.version          = '0.1.0'
  s.summary          = 'Tunebag Device core MethodChannel (libtunebag_core)'
  s.homepage         = 'https://github.com/tunebag/tunebag'
  s.license          = { :type => 'GPL-3.0-or-later' }
  s.author           = { 'Tunebag' => 'dev@tunebag.local' }
  s.source           = { :path => '.' }
  s.osx.deployment_target = '11.0'
  s.swift_version    = '5.0'

  core_lib = ENV['TUNEBAG_CORE_LIB'].to_s.strip

  s.source_files = 'Classes/**/*.{h,c,m,mm,swift}'
  # Weak stubs only exist so a dev build without the Rust dylib still links. When the dylib is
  # linked they must be gone: link order decides whether a weak archive member shadows the
  # dylib's strong symbols.
  s.exclude_files = 'Classes/RustHostStubs.c' unless core_lib.empty?
  s.public_header_files = 'Classes/TunebagCoreEmbed.h'
  s.dependency 'FlutterMacOS'

  other_ldflags = '$(inherited)'
  unless core_lib.empty?
    other_ldflags = "#{other_ldflags} \"#{File.expand_path(core_lib)}\""
  end

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'OTHER_LDFLAGS' => other_ldflags,
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'OTHER_CFLAGS' => '$(inherited) -Wno-deprecated-declarations',
    'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -Wno-deprecated-declarations',
  }
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => other_ldflags,
  }
end
