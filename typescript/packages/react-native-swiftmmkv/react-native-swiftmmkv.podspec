require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))
repo_root = File.expand_path("../../..", __dir__)

Pod::Spec.new do |s|
  s.name         = "react-native-swiftmmkv"
  s.version      = package["version"]
  s.summary      = package["description"]
  s.homepage     = "https://github.com/mhayes853/swift-mmkv"
  s.license      = "MIT"
  s.authors      = "swift-mmkv"

  s.platforms    = { :ios => "16.0" }
  s.source       = { :git => "https://github.com/mhayes853/swift-mmkv.git", :tag => "#{s.version}" }

  s.source_files = "ios/**/*.{h,m,mm}", "cpp/**/*.{h,cpp}"
  s.public_header_files = "ios/**/*.h"

  s.pod_target_xcconfig = {
    "CLANG_CXX_LANGUAGE_STANDARD" => "c++20",
    "HEADER_SEARCH_PATHS" => "\"$(PODS_TARGET_SRCROOT)/cpp\" \"#{repo_root}/Sources/CSwiftMMKV/include\""
  }

  install_modules_dependencies(s)

  if respond_to?(:spm_dependency) && File.exist?(File.join(repo_root, "Package.swift"))
    spm_dependency(
      s,
      url: repo_root,
      requirement: { :kind => "upToNextMajorVersion", :minimumVersion => "0.0.0" },
      products: ["SwiftMMKVC"]
    )
  end
end
