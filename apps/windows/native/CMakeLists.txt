cmake_minimum_required(VERSION 3.20)
project(dingpin_win_media LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(dingpin_win_media SHARED
    dingpin_win_media.cpp
    dingpin_win_media.h
)

target_compile_definitions(dingpin_win_media PRIVATE DINGPIN_WIN_MEDIA_EXPORTS UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)

if(MSVC)
    target_compile_options(dingpin_win_media PRIVATE /W3 /O2 /EHsc)
endif()

target_link_libraries(dingpin_win_media PRIVATE
    user32
    gdi32
    dwmapi
    dxgi
    d3d11
    mfplat
    mfuuid
    mfreadwrite
    ole32
    oleaut32
    strmiids
    avrt
    mmdevapi
    psapi
)

set_target_properties(dingpin_win_media PROPERTIES
    OUTPUT_NAME "dingpin_win_media"
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/out"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_CURRENT_SOURCE_DIR}/out"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_CURRENT_SOURCE_DIR}/out"
)

add_executable(tally-hook
    tally_hook.cpp
)

target_compile_definitions(tally-hook PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)

if(MSVC)
    target_compile_options(tally-hook PRIVATE /W3 /O2 /EHsc)
endif()

set_target_properties(tally-hook PROPERTIES
    OUTPUT_NAME "tally-hook"
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/out"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_CURRENT_SOURCE_DIR}/out"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_CURRENT_SOURCE_DIR}/out"
)
