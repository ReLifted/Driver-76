// Included inside the generic PSP host's install_profile for ULES00740.
// The movie player joins its decoder threads with the callback-aware variant.
// Reuse the host's actual wait queue and timeout handling on the live context.
runtime.register_hle("ThreadManForUser", 0x840E8133u, // sceKernelWaitThreadEndCB
    [deliver_callback](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
        if (!deliver_callback(ctx))
            rt.invoke_import("ThreadManForUser", 0x278C0DF5u, ctx);
    });

// The guest uses the older UMD, RTC, display, GE and semaphore query entry
// points during initialization and mode transitions.
runtime.register_hle("ThreadManForUser", 0xBC6FEBC5u, // sceKernelReferSemaStatus
    [](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
        const auto uid = static_cast<std::int32_t>(ctx.gpr[4]);
        const auto info = ctx.gpr[5];
        const auto it = semaphore_table.semaphores.find(uid);
        if (it == semaphore_table.semaphores.end()) {
            ctx.set_gpr(2, 0x80020199u);
            return;
        }
        auto &mem = rt.memory();
        if (!mem.contains(info, 56u)) {
            ctx.set_gpr(2, 0x800200D3u);
            return;
        }
        mem.zero(info, 56u);
        mem.store32(info, 56u);
        const auto len = std::min<std::size_t>(it->second.name.size(), 31u);
        for (std::size_t i = 0u; i < len; ++i)
            mem.store8(info + 4u + static_cast<std::uint32_t>(i),
                       static_cast<std::uint8_t>(it->second.name[i]));
        mem.store32(info + 44u, static_cast<std::uint32_t>(it->second.count));
        mem.store32(info + 48u, static_cast<std::uint32_t>(it->second.maximum));
        mem.store32(info + 52u, static_cast<std::uint32_t>(it->second.waiters.size()));
        set_success(ctx);
    });

runtime.register_hle("sceGe_user", 0xB448EC0Du, // sceGeBreak
    [](psprecomp::Runtime &rt, psprecomp::AllegrexContext &ctx) {
        const auto mode = ctx.gpr[4];
        if (mode > 1u) {
            ctx.set_gpr(2, 0x800001FEu);
            return;
        }
        if (ge_async_running())
            (void)ge_async_wait_idle(rt);
        std::uint32_t broken = 0u;
        if (!ge_list_table.queue.empty()) {
            broken = ge_list_table.queue.front();
            if (mode == 1u) {
                for (std::uint32_t id : ge_list_table.queue) {
                    if (auto found = ge_list_table.lists.find(id); found != ge_list_table.lists.end())
                        found->second.state = GeListState::None;
                }
                ge_list_table.queue.clear();
            } else {
                if (auto found = ge_list_table.lists.find(broken); found != ge_list_table.lists.end())
                    found->second.state = GeListState::None;
                ge_list_table.queue.erase(ge_list_table.queue.begin());
            }
        }
        ge_state.offset_address = 0u;
        ctx.set_gpr(2, mode == 1u ? 0u : broken);
    });

runtime.register_hle("sceDisplay", 0x7ED59BC4u, // sceDisplaySetHoldMode
    [](psprecomp::Runtime &, psprecomp::AllegrexContext &ctx) {
        set_success(ctx);
    });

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
