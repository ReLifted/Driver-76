// Runtime local achievements tracker & DX12 toast queue for Driver '76 ReLifted.
// Tracks progress from both savedata loads/writes and live guest RAM (0x08D0DA40 /
// *(uint32_t*)0x08C3E1B0), so achievements unlock immediately even with autosave off
// and retroactively sync with existing saves without modifying PSP save files.

struct D76AchievementToast {
    std::string header;
    std::string title;
    std::string subtitle;
};

struct D76AchievementsRuntime {
    std::mutex mutex;
    bool initialized = false;
    std::filesystem::path root_dir;
    d76::AchievementStore store;
    std::vector<D76AchievementToast> queue;
    std::chrono::steady_clock::time_point active_started{};
    bool has_active = false;
    std::atomic<bool> toast_active{false};
    std::uint64_t last_poll_vblank = 0u;
    std::uint64_t last_progress_hash = 0u;
};

D76AchievementsRuntime &d76_achievements_runtime() {
    static D76AchievementsRuntime s;
    return s;
}

int d76_ach_lang_index() noexcept {
    static const int lang = []() {
        const char *env = std::getenv("DRIVER76_LANGUAGE");
        return env ? d76::language_code_to_index(env) : 0;
    }();
    return lang;
}

const char *d76_ach_toast_header(int lang) noexcept {
    switch (lang) {
    case 1: return "LOGRO DESBLOQUEADO";
    case 2: return "SUCCES DEBLOQUE";
    case 3: return "ERFOLG FREIGESCHALTET";
    case 4: return "OBIETTIVO SBLOCCATO";
    default: return "ACHIEVEMENT UNLOCKED";
    }
}

const char *d76_ach_synced_label(int lang) noexcept {
    switch (lang) {
    case 1: return "LOGROS SINCRONIZADOS";
    case 2: return "SUCCES SYNCHRONISES";
    case 3: return "ERFOLGE SYNCHRONISIERT";
    case 4: return "OBIETTIVI SINCRONIZZATI";
    default: return "ACHIEVEMENTS SYNCED";
    }
}

void d76_ach_enqueue_unlocked_locked(D76AchievementsRuntime &rt,
                                     const std::vector<d76::AchievementId> &unlocked) {
    if (unlocked.empty()) return;
    const int lang = d76_ach_lang_index();
    const std::size_t total_unlocked = rt.store.unlocked_count();
    const char *hdr = d76_ach_toast_header(lang);
    const bool diag = std::getenv("DRIVER76_ACHIEVEMENTS_DIAG") != nullptr;

    for (const d76::AchievementId id : unlocked) {
        const auto &def = d76::achievement_def(id);
        const std::string log_msg =
            std::string("achievement unlocked: ") + def.key + " (" +
            d76::achievement_title(id, lang) + ") [" +
            std::to_string(total_unlocked) + "/" + std::to_string(d76::kAchievementCount) + "]";
        vcs::runtime_log_line(log_msg);
        if (diag) {
            std::cerr << "[achievements] " << log_msg << "\n";
        }
    }

    if (unlocked.size() <= 3u) {
        for (const d76::AchievementId id : unlocked) {
            D76AchievementToast t;
            t.header = hdr;
            t.title = d76::achievement_title(id, lang);
            t.subtitle = std::to_string(total_unlocked) + "/" +
                         std::to_string(d76::kAchievementCount) + "  " +
                         d76::achievement_desc(id, lang);
            rt.queue.push_back(std::move(t));
        }
    } else {
        // Retroactive multi-unlock (e.g. loading an existing save): highlight the
        // highest milestone plus a compact summary so gameplay is never spammed.
        const d76::AchievementId highlight = unlocked.back();
        D76AchievementToast first;
        first.header = hdr;
        first.title = d76::achievement_title(highlight, lang);
        first.subtitle = "+" + std::to_string(unlocked.size() - 1u) + " " +
                         d76_ach_synced_label(lang) + "  (" +
                         std::to_string(total_unlocked) + "/" +
                         std::to_string(d76::kAchievementCount) + ")";
        rt.queue.push_back(std::move(first));
    }

    if (!rt.has_active && !rt.queue.empty()) {
        rt.has_active = true;
        rt.active_started = std::chrono::steady_clock::now();
    }
    rt.toast_active.store(rt.has_active, std::memory_order_release);
}

void d76_ach_ensure_loaded_locked(D76AchievementsRuntime &rt, const std::filesystem::path &root) {
    if (rt.initialized && rt.root_dir == root) return;
    rt.root_dir = root;
    rt.initialized = true;
    (void)d76::load_achievement_store(d76::achievements_file_path(root), rt.store);
}

void d76_ach_apply_progress(const std::filesystem::path &root, const d76::SaveProgress &progress) {
    if (!progress.valid) return;
    auto &rt = d76_achievements_runtime();
    std::lock_guard<std::mutex> lock(rt.mutex);
    d76_ach_ensure_loaded_locked(rt, root);

    std::vector<d76::AchievementId> newly_unlocked;
    const std::size_t added = d76::evaluate_and_unlock(progress, rt.store, &newly_unlocked);
    const auto ini_path = d76::achievements_file_path(root);
    std::error_code ec;
    const bool need_write = (added > 0u) ||
        (rt.store.unlocked_count() > 0u && !std::filesystem::is_regular_file(ini_path, ec));
    if (need_write) {
        (void)d76::save_achievement_store(ini_path, rt.store);
    }
    if (!newly_unlocked.empty()) {
        d76_ach_enqueue_unlocked_locked(rt, newly_unlocked);
    }
}

void d76_achievements_on_savedata_file(const std::filesystem::path &root,
                                       const std::filesystem::path &data_path) {
    d76::SaveProgress progress{};
    if (d76::load_save_file_progress(data_path, progress)) {
        d76_ach_apply_progress(root, progress);
    }
}

std::uint64_t d76_ach_progress_fingerprint(const d76::SaveProgress &p) noexcept {
    std::uint64_t h = 14695981039346656037ull;
    auto mix = [&](std::uint64_t v) {
        h ^= v;
        h *= 1099511628211ull;
    };
    mix(p.current_chapter);
    mix(p.chapters_completed);
    mix(p.story_missions_completed);
    mix(p.story_completed ? 1u : 0u);
    mix(p.side_missions_completed);
    mix(p.side_missions_perfect);
    mix(p.game_unlockables);
    mix(p.garage_vehicles);
    mix(p.cash);
    mix(p.stars_collected);
    for (unsigned char c : p.profile_name) mix(c);
    return h;
}

void d76_achievements_poll_live(psprecomp::Runtime &runtime) {
    auto &rt = d76_achievements_runtime();
    if (display_vblank_index < 60u) return;
    if (display_vblank_index - rt.last_poll_vblank < 60u) return;
    rt.last_poll_vblank = display_vblank_index;

    const auto &mem = runtime.memory();
    std::uint32_t profile_addr = 0u;
    if (mem.contains(d76::kGuestProfilePtrAddr, 4u)) {
        const std::uint32_t ptr = mem.load32(d76::kGuestProfilePtrAddr);
        if (ptr != 0u && mem.contains(ptr, d76::kSaveDataSize)) {
            profile_addr = ptr;
        }
    }
    if (profile_addr == 0u && mem.contains(d76::kGuestProfileStaticAddr, d76::kSaveDataSize)) {
        profile_addr = d76::kGuestProfileStaticAddr;
    }
    if (profile_addr == 0u) return;

    const std::uint8_t *raw = mem.raw_pointer(profile_addr, d76::kSaveDataSize);
    if (!raw) return;

    d76::SaveProgress progress{};
    if (!d76::parse_save_progress(raw, d76::kSaveDataSize, progress)) return;

    const std::uint64_t fp = d76_ach_progress_fingerprint(progress);
    if (fp == rt.last_progress_hash && rt.initialized) return;
    rt.last_progress_hash = fp;

    d76_ach_apply_progress(savedata_root(runtime), progress);
}
