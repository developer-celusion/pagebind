Pod::Spec.new do |s|
  s.name             = 'pagebind'
  s.version          = '0.9.2'
  s.summary          = 'Headless capture-to-PDF Flutter plugin.'
  s.description      = <<-DESC
Headless Flutter plugin for Android and iOS that captures or picks images from
the camera, photo picker, or document picker, compresses them, and binds them
into a single PDF.
                       DESC
  s.homepage         = 'https://github.com/developer-celusion/pagebind'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Antarix Tandon' => 'antarix@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'pagebind/Sources/pagebind/**/*.swift'
  s.dependency 'Flutter'
  s.platform         = :ios, '14.0'

  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version    = '5.0'
  s.resource_bundles = { 'pagebind_privacy' => ['pagebind/Sources/pagebind/PrivacyInfo.xcprivacy'] }
end
