cmake_minimum_required(VERSION 3.22.1)
project(react_native_swiftmmkv)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(ReactAndroid REQUIRED CONFIG)
find_package(fbjni REQUIRED CONFIG)

set(SWIFTMMKV_JNILIBS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/src/main/jniLibs/${ANDROID_ABI}")
set(SWIFTMMKV_REPO_INCLUDE "${CMAKE_CURRENT_SOURCE_DIR}/../../../../Sources/CSwiftMMKV/include")

add_library(swiftmmkv_c SHARED IMPORTED)
set_target_properties(swiftmmkv_c PROPERTIES
  IMPORTED_LOCATION "${SWIFTMMKV_JNILIBS_DIR}/libSwiftMMKVCDynamic.so"
)

add_library(react_native_swiftmmkv SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/SwiftMMKVHostObject.cpp"
  "${CMAKE_CURRENT_SOURCE_DIR}/src/main/cpp/SwiftMMKVAndroidJNI.cpp"
)

target_include_directories(react_native_swiftmmkv PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../cpp"
  "${CMAKE_CURRENT_SOURCE_DIR}/src/main/cpp/include"
  "${SWIFTMMKV_REPO_INCLUDE}"
)

target_link_libraries(react_native_swiftmmkv
  swiftmmkv_c
  ReactAndroid::jsi
  ReactAndroid::reactnative
  fbjni::fbjni
  log
)
