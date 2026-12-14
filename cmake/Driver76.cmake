# Extend the pinned generic host without modifying the dependency checkout.
# The module table and guest clock are private to the host translation unit.
function(driver76_profile)
    if(NOT TARGET PSPNative)
        message(FATAL_ERROR "PSPRecomp did not create its generic host")
    endif()
    set(original "${CMAKE_SOURCE_DIR}/host/vcs_profile.cpp")
    set(extension "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../src/driver76.inl")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}" "${extension}")
    file(READ "${original}" host)
    file(READ "${extension}" driver)
    set(anchor "static const auto tick_now = current_tick;")
    string(FIND "${host}" "${anchor}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Unexpected PSPRecomp host version")
    endif()
    string(REPLACE "${anchor}" "${anchor}\n${driver}" host "${host}")
    # sceIoReadAsync invokes sceIoRead with a *copy* of the CPU registers.
    # Switching guest threads there discards the resumed state with that copy,
    # leaving a pending read forever on the first resource in ALL.PSP.
    set(worker "const std::int32_t worker_uid = thread_table.current_uid;")
    string(FIND "${host}" "${worker}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Cannot find the PSPRecomp I/O handoff")
    endif()
    string(REPLACE "${worker}"
        "if (&ctx != &runtime.cpu()) { ctx.set_gpr(2, return_value); return false; }\n    ${worker}"
        host "${host}")
    set(adapted "${CMAKE_BINARY_DIR}/driver76_profile.cpp")
    file(CONFIGURE OUTPUT "${adapted}" CONTENT "${host}" @ONLY)
    get_target_property(sources PSPNative SOURCES)
    if(NOT original IN_LIST sources)
        message(FATAL_ERROR "Cannot find the generic profile in PSPNative")
    endif()
    list(REMOVE_ITEM sources "${original}")
    list(APPEND sources "${adapted}")
    set_property(TARGET PSPNative PROPERTY SOURCES "${sources}")
endfunction()

cmake_language(DEFER CALL driver76_profile)
