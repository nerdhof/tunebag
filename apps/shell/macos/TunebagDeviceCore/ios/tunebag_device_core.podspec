#
# TunebagDeviceCore — iOS MethodChannel (stub host until tunebag-core xcframework).
#
Pod::Spec.new do |s|
  s.name             = 'tunebag_device_core'
  s.version          = '0.1.0'
  s.summary          = 'Tunebag Device core MethodChannel (iOS stub → tunebag-core)'
  s.homepage         = 'https://github.com/tunebag/tunebag'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'Tunebag' => 'dev@tunebag.local' }
  s.source           = { :path => '.' }
  s.platform         = :ios, '13.0'
  s.swift_version    = '5.0'

  s.source_files = 'Classes/**/*'
  s.dependency 'Flutter'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end