// Included inside the generic PSP host's install_profile for ULES00740.
// The movie player joins its decoder threads with the callback-aware variant.
// Reuse the host's actual wait queue and timeout handling on the live context.
runtime.register_hle("ThreadManForUser", 0x840E8133u, // sceKernelWaitThreadEndCB
    [deliver_callback](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
        if (!deliver_callback(ctx))
            rt.invoke_import("ThreadManForUser", 0x278C0DF5u, ctx);
    });

// The guest uses the older UMD and RTC entry points during initialization.
runtime.register_hle("sceUmdUser", 0x340B7686u, // sceUmdGetDiscInfo
    [](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
        const auto info = ctx.gpr[4];
        auto &mem = rt.memory();
        if (!mem.contains(info, 8u) || mem.load32(info) != 8u) {
            ctx.set_gpr(2, 0x80010016u);
            return;
        }
        mem.store32(info + 4u, 0x10u); // UMD game disc
        set_success(ctx);
    });

runtime.register_hle("sceRtc", 0x011F03C1u, // sceRtcGetAccumulativeTime
    [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) {
        const auto ticks = tick_now();
        ctx.set_gpr(2, static_cast<std::uint32_t>(ticks));
        ctx.set_gpr(3, static_cast<std::uint32_t>(ticks >> 32));
    });

// Driver requests PSMF.PRX by sector inside ALL.PSP. Compare with the standalone
// copy on the same disc before handing its ID to the host's module lifecycle.
runtime.register_hle("ModuleMgrForUser", 0x977DE386u, // sceKernelLoadModule
    [](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
        auto path = rt.memory().read_c_string(ctx.gpr[4], 256u);
        std::replace(path.begin(), path.end(), '\\', '/');
        const auto file = rt.game_root() / "PSP_GAME/USRDIR/PRX/MODULE/PSMF.PRX";
        bool supported = path == "disc0:/PSP_GAME/USRDIR/PRX/MODULE/PSMF.PRX";
        unsigned sector = 0, size = 0;
        if (std::sscanf(path.c_str(), "disc0:/sce_lbn0x%x_size0x%x", &sector, &size) == 2 &&
            size == 7456u) {
            std::vector<std::uint8_t> bytes(size), expected(size);
            VirtualDiscHandle region{static_cast<std::uint64_t>(sector) * 2048u, size, 0u};
            std::ifstream reference(file, std::ios::binary);
            supported = reference.read(reinterpret_cast<char *>(expected.data()), size)
                     && read_virtual_disc(region, bytes) == size && bytes == expected;
        }
        if (!supported || !std::filesystem::is_regular_file(file)) {
            std::cerr << "[driver76] Unsupported module: " << path << "\n";
            ctx.set_gpr(2, 0x80010002u);
            return;
        }
        const auto uid = next_module_uid++;
        loaded_modules.emplace(uid, false);
        if (std::getenv("PSPRECOMP_IO_DIAG"))
            std::cerr << "[driver76] Loaded " << path << " uid=" << uid << "\n";
        ctx.set_gpr(2, static_cast<std::uint32_t>(uid));
    });
