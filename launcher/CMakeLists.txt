cmake_minimum_required(VERSION 3.20)
project(Driver76Launcher LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

add_executable(Driver76Launcher WIN32
    main.cpp
    config.cpp
    disc_setup.cpp
    save_slots.cpp
    launcher.rc
)
set_target_properties(Driver76Launcher PROPERTIES
    OUTPUT_NAME "Driver 76 ReLifted"
)
set_source_files_properties(launcher.rc PROPERTIES
    OBJECT_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/../assets/driver76.ico;${CMAKE_CURRENT_SOURCE_DIR}/../assets/driver76-logo.bmp"
)
target_compile_definitions(Driver76Launcher PRIVATE UNICODE _UNICODE)
target_link_options(Driver76Launcher PRIVATE /MANIFEST:NO)
target_link_libraries(Driver76Launcher PRIVATE
    user32 gdi32 msimg32 comctl32 comdlg32 shell32 bcrypt dxgi dwmapi
)

add_executable(launcher_tests
    test_launcher.cpp
    config.cpp
    disc_setup.cpp
    save_slots.cpp
)
target_compile_definitions(launcher_tests PRIVATE UNICODE _UNICODE)
target_link_libraries(launcher_tests PRIVATE bcrypt)
