Pod::Spec.new do |s|
  s.name             = 'DetourExperiments'
  s.version          = '1.2.0'
  s.summary          = 'A/B/n experiments and feature flags for native iOS apps that use Detour.'

  s.description      = <<-DESC
    Detour Experiments assigns variants of experiments and feature flags with the
    remote config from the Detour dashboard, and reports exposures and outcomes.
    It shares the device ID of the Detour SDK.
  DESC

  s.homepage         = 'https://github.com/software-mansion-labs/ios-detour'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'Software Mansion' => 'contact@godetour.dev' }
  s.source           = {
    :git => 'https://github.com/software-mansion-labs/ios-detour.git',
    :tag => s.version.to_s
  }

  s.ios.deployment_target = '15.0'
  s.swift_version         = '5.5'

  # The same release as Detour: this module reads the device ID through `Detour.deviceID()`.
  s.dependency 'Detour', s.version.to_s

  s.source_files = 'Sources/DetourExperiments/**/*.swift'

  s.resource_bundles = {
    'DetourExperiments' => ['Sources/DetourExperiments/Resources/PrivacyInfo.xcprivacy']
  }
end
