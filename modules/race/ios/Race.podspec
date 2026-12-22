Pod::Spec.new do |s|
  s.name = 'Race'
  s.version = '1.0.0'
  s.summary = 'The part of the test app that works with the screen locked'
  s.homepage = 'https://docs.expo.dev/modules/overview/'
  s.license = 'UNLICENSED'
  s.author = 'local'
  s.source = { git: '' }
  s.platforms = { :ios => '16.4' }
  s.swift_version = '5.9'
  s.static_framework = true
  s.dependency 'ExpoModulesCore'
  s.source_files = '**/*.swift'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
