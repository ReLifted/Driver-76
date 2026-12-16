#include "audio_output.hpp"
#include "audio_resampler.hpp"
#include "vcs_config.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <iostream>
#include <limits>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <mmsystem.h>
#if defined(PSP_PORT_AUDIO)
#include "port_input.h"
#endif

namespace vcs {
namespace {

constexpr std::uint32_t kSampleRate = StreamingLinearResampler::kOutputRate;
constexpr std::uint32_t kOutputChannels = 2u;
constexpr std::size_t kBlockFrames = 512u;
constexpr std::size_t kBlockSamples = kBlockFrames * kOutputChannels;
constexpr std::size_t kBlockCount = 24u;
constexpr std::size_t kMaxPendingBlocks = 32u;
constexpr std::size_t kDefaultPrebufferBlocks = 6u;
constexpr std::uint64_t kMixSafetyFrames = 2048u;
constexpr std::size_t kRingFrames = kSampleRate * 2u;
constexpr std::size_t kGuestChannels = 9u;
constexpr std::uint64_t kChannelDiscontinuityFrames = 64u;

using PcmBlock = std::array<std::int16_t, kBlockSamples>;

std::atomic<bool> g_d76_audio_focus_muted{false};

bool diagnostics_enabled() {
    static const bool enabled = std::getenv("PSPRECOMP_AUDIO_DIAG") != nullptr;
    return enabled;
}

bool summary_diagnostics_enabled() {
    static const bool enabled = [] {
        const char *text = std::getenv("PSPRECOMP_AUDIO_SUMMARY");
        if (text != nullptr)
            return *text != '\0' && std::strcmp(text, "0") != 0;
        return vcs_configuration().audio.diagnostics;
    }();
    return enabled;
}

std::size_t configured_prebuffer_blocks() {
    const char *text = std::getenv("PSPRECOMP_AUDIO_PREBUFFER_BLOCKS");
    if (text == nullptr || *text == '\0')
        return std::clamp<std::size_t>(vcs_configuration().audio.prebuffer_blocks,
                                       2u, kBlockCount - 2u);
    char *end = nullptr;
    const unsigned long value = std::strtoul(text, &end, 0);
    if (end == text || *end != '\0') return kDefaultPrebufferBlocks;
    return std::clamp<std::size_t>(static_cast<std::size_t>(value), 2u, kBlockCount - 2u);
}

struct Block {
    WAVEHDR header{};
    PcmBlock samples{};
};

// Dedicated background thread that owns all WinMM waveOut* calls so driver
// stalls in waveOutWrite/waveOutReset (20-65 ms on some Windows audio paths)
// never block the main emulation / render thread.
struct AsyncWaveOut {
    std::mutex mutex;
    std::condition_variable cv;
    std::thread worker;
    std::deque<PcmBlock> pending;
    bool running{};
    bool stop_requested{};
    bool flush_requested{};
    std::size_t prebuffer_blocks{kDefaultPrebufferBlocks};
    std::size_t recovery_prebuffer_blocks{kDefaultPrebufferBlocks * 2u};
    std::atomic<bool> failed{false};
    std::atomic<bool> playback_started{false};
    std::atomic<bool> recovering_from_underrun{false};
    std::atomic<std::size_t> outstanding_estimate{0u};
    std::atomic<std::uint64_t> queued_blocks{0u};
    std::atomic<std::uint64_t> underrun_rebuffers{0u};

    ~AsyncWaveOut() { stop(); }

    void start(std::size_t prebuffer, std::size_t recovery) {
        std::lock_guard<std::mutex> lock(mutex);
        if (running) return;
        prebuffer_blocks = prebuffer;
        recovery_prebuffer_blocks = recovery;
        stop_requested = false;
        flush_requested = false;
        pending.clear();
        failed.store(false, std::memory_order_release);
        playback_started.store(false, std::memory_order_release);
        recovering_from_underrun.store(false, std::memory_order_release);
        outstanding_estimate.store(0u, std::memory_order_release);
        queued_blocks.store(0u, std::memory_order_release);
        underrun_rebuffers.store(0u, std::memory_order_release);
        running = true;
        worker = std::thread(&AsyncWaveOut::worker_main, this);
    }

    void push_block(const PcmBlock &block) {
        if (failed.load(std::memory_order_acquire)) return;
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (!running) return;
            while (pending.size() >= kMaxPendingBlocks) pending.pop_front();
            pending.push_back(block);
        }
        cv.notify_one();
    }

    void request_flush() {
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (!running) return;
            pending.clear();
            flush_requested = true;
        }
        cv.notify_one();
    }

    void stop() {
        std::thread to_join;
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (!running) return;
            stop_requested = true;
            pending.clear();
            running = false;
            to_join = std::move(worker);
        }
        cv.notify_all();
        if (to_join.joinable()) to_join.join();
        playback_started.store(false, std::memory_order_release);
        recovering_from_underrun.store(false, std::memory_order_release);
        outstanding_estimate.store(0u, std::memory_order_release);
    }

private:
    static std::size_t count_hw_outstanding(const std::vector<Block> &blocks) noexcept {
        std::size_t count = 0u;
        for (const Block &block : blocks) {
            if ((block.header.dwFlags & WHDR_PREPARED) != 0u &&
                (block.header.dwFlags & WHDR_DONE) == 0u) {
                ++count;
            }
        }
        return count;
    }

    static void reap_done_headers(HWAVEOUT device, std::vector<Block> &blocks) noexcept {
        for (Block &block : blocks) {
            if ((block.header.dwFlags & WHDR_PREPARED) != 0u &&
                (block.header.dwFlags & WHDR_DONE) != 0u) {
                (void)waveOutUnprepareHeader(device, &block.header, sizeof(WAVEHDR));
            }
        }
    }

    void worker_main() {
        WAVEFORMATEX format{};
        format.wFormatTag = WAVE_FORMAT_PCM;
        format.nChannels = static_cast<WORD>(kOutputChannels);
        format.nSamplesPerSec = kSampleRate;
        format.wBitsPerSample = 16u;
        format.nBlockAlign = static_cast<WORD>(kOutputChannels * sizeof(std::int16_t));
        format.nAvgBytesPerSec = kSampleRate * format.nBlockAlign;

        HANDLE done_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        UINT device_id = WAVE_MAPPER;
#if defined(PSP_PORT_AUDIO)
        device_id = static_cast<UINT>(port_input_waveout_device(nullptr));
#endif
        HWAVEOUT device = nullptr;
        const DWORD_PTR callback = reinterpret_cast<DWORD_PTR>(done_event);
        const DWORD callback_flags = done_event != nullptr ? CALLBACK_EVENT : CALLBACK_NULL;
        MMRESULT open_result = waveOutOpen(&device, device_id, &format, callback, 0, callback_flags);
        if (open_result != MMSYSERR_NOERROR && device_id != WAVE_MAPPER) {
            device_id = WAVE_MAPPER;
            open_result = waveOutOpen(&device, WAVE_MAPPER, &format, callback, 0, callback_flags);
        }
        if (open_result != MMSYSERR_NOERROR) {
            if (diagnostics_enabled())
                std::cerr << "[audio-host] waveOutOpen failed code=" << open_result << "\n";
            if (done_event != nullptr) CloseHandle(done_event);
            failed.store(true, std::memory_order_release);
            return;
        }
        {
            WAVEOUTCAPSA caps{};
            const bool named = waveOutGetDevCapsA(reinterpret_cast<UINT_PTR>(device), &caps, sizeof caps) ==
                               MMSYSERR_NOERROR;
            std::cerr << "[audio-host] output: " << (named ? caps.szPname : "?")
                      << (device_id == WAVE_MAPPER ? " (system default)" : "") << "\n";
        }
        (void)waveOutPause(device);
        if (diagnostics_enabled()) {
            std::cerr << "[audio-host] waveOut async 44100Hz stereo block_frames=" << kBlockFrames
                      << " blocks=" << kBlockCount
                      << " prebuffer_blocks=" << prebuffer_blocks
                      << " prebuffer_ms="
                      << (prebuffer_blocks * kBlockFrames * 1000u / kSampleRate) << "\n";
        }

        std::vector<Block> blocks(kBlockCount);
        std::size_t next_block = 0u;
        bool started = false;
        bool recovering = false;

        for (;;) {
            bool do_stop = false;
            bool do_flush = false;
            std::size_t pending_size = 0u;
            {
                std::unique_lock<std::mutex> lock(mutex);
                if (!stop_requested && !flush_requested && pending.empty()) {
                    if (started) {
                        cv.wait_for(lock, std::chrono::milliseconds(5), [this] {
                            return stop_requested || flush_requested || !pending.empty();
                        });
                    } else {
                        cv.wait(lock, [this] {
                            return stop_requested || flush_requested || !pending.empty();
                        });
                    }
                }
                do_stop = stop_requested;
                do_flush = flush_requested;
                flush_requested = false;
                pending_size = pending.size();
            }

            if (do_stop) break;

            if (do_flush) {
                if (!started) (void)waveOutRestart(device);
                (void)waveOutReset(device);
                for (Block &block : blocks) {
                    if ((block.header.dwFlags & WHDR_PREPARED) != 0u)
                        (void)waveOutUnprepareHeader(device, &block.header, sizeof(WAVEHDR));
                }
                (void)waveOutPause(device);
                next_block = 0u;
                started = false;
                recovering = false;
                playback_started.store(false, std::memory_order_release);
                recovering_from_underrun.store(false, std::memory_order_release);
                outstanding_estimate.store(0u, std::memory_order_release);
                continue;
            }

            reap_done_headers(device, blocks);

            bool hw_full = false;
            for (;;) {
                Block &slot = blocks[next_block];
                if ((slot.header.dwFlags & WHDR_PREPARED) != 0u) {
                    if ((slot.header.dwFlags & WHDR_DONE) == 0u) {
                        hw_full = true;
                        break;
                    }
                    (void)waveOutUnprepareHeader(device, &slot.header, sizeof(WAVEHDR));
                }

                PcmBlock pcm{};
                {
                    std::lock_guard<std::mutex> lock(mutex);
                    if (stop_requested || flush_requested || pending.empty()) {
                        pending_size = pending.size();
                        break;
                    }
                    pcm = pending.front();
                    pending.pop_front();
                    pending_size = pending.size();
                }

                slot.samples = pcm;
                slot.header = WAVEHDR{};
                slot.header.lpData = reinterpret_cast<LPSTR>(slot.samples.data());
                slot.header.dwBufferLength = static_cast<DWORD>(slot.samples.size() * sizeof(std::int16_t));
                const MMRESULT prep = waveOutPrepareHeader(device, &slot.header, sizeof(WAVEHDR));
                if (prep != MMSYSERR_NOERROR) {
                    if (diagnostics_enabled())
                        std::cerr << "[audio-host] waveOutPrepareHeader failed code=" << prep << "\n";
                    break;
                }
                const MMRESULT wr = waveOutWrite(device, &slot.header, sizeof(WAVEHDR));
                if (wr != MMSYSERR_NOERROR) {
                    if (diagnostics_enabled())
                        std::cerr << "[audio-host] waveOutWrite failed code=" << wr << "\n";
                    (void)waveOutUnprepareHeader(device, &slot.header, sizeof(WAVEHDR));
                    break;
                }

                next_block = (next_block + 1u) % blocks.size();
                queued_blocks.fetch_add(1u, std::memory_order_relaxed);

                const std::size_t hw_out = count_hw_outstanding(blocks);
                const std::size_t target = recovering ? recovery_prebuffer_blocks : prebuffer_blocks;
                if (!started && hw_out >= target) {
                    if (waveOutRestart(device) == MMSYSERR_NOERROR) {
                        started = true;
                        recovering = false;
                        playback_started.store(true, std::memory_order_release);
                        recovering_from_underrun.store(false, std::memory_order_release);
                        if (diagnostics_enabled())
                            std::cerr << "[audio-host] waveOut started with "
                                      << queued_blocks.load(std::memory_order_relaxed)
                                      << " prebuffered blocks\n";
                    }
                }
            }

            const std::size_t hw_out = count_hw_outstanding(blocks);
            if (started && hw_out == 0u && pending_size == 0u) {
                (void)waveOutPause(device);
                underrun_rebuffers.fetch_add(1u, std::memory_order_relaxed);
                started = false;
                recovering = true;
                playback_started.store(false, std::memory_order_release);
                recovering_from_underrun.store(true, std::memory_order_release);
            }
            outstanding_estimate.store(hw_out + pending_size, std::memory_order_release);

            if (hw_full) {
                if (done_event != nullptr)
                    (void)WaitForSingleObject(done_event, 5u);
                else
                    Sleep(2u);
            }
        }

        if (!started) (void)waveOutRestart(device);
        (void)waveOutReset(device);
        for (Block &block : blocks) {
            if ((block.header.dwFlags & WHDR_PREPARED) != 0u)
                (void)waveOutUnprepareHeader(device, &block.header, sizeof(WAVEHDR));
        }
        (void)waveOutClose(device);
        if (done_event != nullptr) CloseHandle(done_event);
    }
};

struct ChannelStream {
    StreamingLinearResampler resampler;
    std::uint64_t cursor{};
    std::uint64_t last_guest_time_us{};
    std::uint32_t source_rate{kSampleRate};
    bool stereo{true};
    bool active{};
};

struct AudioState {
    std::mutex mutex;
    AsyncWaveOut writer;
    std::vector<std::int32_t> ring;
    std::uint64_t output_frame{};
    std::uint64_t guest_anchor_us{};
    bool timeline_anchored{};
    std::uint64_t last_advance_guest_us{};
    bool has_advance{};
    bool focus_muted_active{};
    std::array<ChannelStream, kGuestChannels> channels{};
    std::uint64_t late_frames_dropped{};
    std::uint64_t overrun_frames_dropped{};
    std::uint64_t timeline_resyncs{};
    std::uint64_t submit_calls{};
    std::uint64_t submit_cpu_ns{};
    std::uint64_t submit_cpu_max_ns{};
    std::uint64_t last_summary_guest_us{};
    std::ofstream wav_capture;
    std::ofstream diagnostics_log;
    std::uint64_t wav_frames{};
    std::size_t prebuffer_blocks{kDefaultPrebufferBlocks};
    std::size_t recovery_prebuffer_blocks{kDefaultPrebufferBlocks * 2u};
    bool opened{};
};

AudioState &audio_state() {
    static AudioState state;
    return state;
}

void wav_write_u16(std::ostream &out, std::uint16_t value) {
    const std::array<char, 2> bytes{
        static_cast<char>(value & 0xFFu), static_cast<char>((value >> 8u) & 0xFFu)};
    out.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
}

void wav_write_u32(std::ostream &out, std::uint32_t value) {
    const std::array<char, 4> bytes{
        static_cast<char>(value & 0xFFu), static_cast<char>((value >> 8u) & 0xFFu),
        static_cast<char>((value >> 16u) & 0xFFu), static_cast<char>((value >> 24u) & 0xFFu)};
    out.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
}

void wav_write_header(std::ostream &out, std::uint64_t frames) {
    const std::uint64_t payload64 = frames * kOutputChannels * sizeof(std::int16_t);
    const std::uint32_t payload = static_cast<std::uint32_t>(
        std::min<std::uint64_t>(payload64, 0xFFFFFFFFull - 44u));
    out.write("RIFF", 4); wav_write_u32(out, 36u + payload);
    out.write("WAVEfmt ", 8); wav_write_u32(out, 16u);
    wav_write_u16(out, 1u); wav_write_u16(out, static_cast<std::uint16_t>(kOutputChannels));
    wav_write_u32(out, kSampleRate);
    wav_write_u32(out, kSampleRate * kOutputChannels * sizeof(std::int16_t));
    wav_write_u16(out, static_cast<std::uint16_t>(kOutputChannels * sizeof(std::int16_t)));
    wav_write_u16(out, 16u);
    out.write("data", 4); wav_write_u32(out, payload);
}

void open_wav_capture(AudioState &state) {
    const char *path = std::getenv("PSPRECOMP_AUDIO_WAV");
    if (path == nullptr || *path == '\0') return;
    state.wav_capture.open(path, std::ios::binary | std::ios::trunc);
    if (!state.wav_capture) {
        if (diagnostics_enabled())
            std::cerr << "[audio-host] unable to create WAV capture: " << path << "\n";
        return;
    }
    wav_write_header(state.wav_capture, 0u);
    state.wav_frames = 0u;
    if (diagnostics_enabled())
        std::cerr << "[audio-host] WAV capture: " << path << "\n";
}

void close_wav_capture(AudioState &state) {
    if (!state.wav_capture.is_open()) return;
    state.wav_capture.flush();
    state.wav_capture.seekp(0, std::ios::beg);
    wav_write_header(state.wav_capture, state.wav_frames);
    state.wav_capture.close();
}

bool ensure_device(AudioState &state) {
    if (state.opened) return !state.writer.failed.load(std::memory_order_acquire);

    state.ring.assign(kRingFrames * kOutputChannels, 0);
    state.output_frame = 0u;
    state.prebuffer_blocks = configured_prebuffer_blocks();
    state.recovery_prebuffer_blocks = std::clamp<std::size_t>(
        vcs_configuration().audio.recovery_prebuffer_blocks,
        state.prebuffer_blocks, kBlockCount - 2u);
    if (summary_diagnostics_enabled()) {
        const auto path = vcs_configuration().executable_directory / "VCSAudio.log";
        state.diagnostics_log.open(path, std::ios::out | std::ios::trunc);
        if (state.diagnostics_log)
            state.diagnostics_log << "[audio-log] block_frames=" << kBlockFrames
                                  << " startup_blocks=" << state.prebuffer_blocks
                                  << " recovery_blocks=" << state.recovery_prebuffer_blocks
                                  << "\n";
    }
    open_wav_capture(state);
    state.writer.start(state.prebuffer_blocks, state.recovery_prebuffer_blocks);
    state.opened = true;
    return true;
}

std::uint64_t guest_frame_for(const AudioState &state, std::uint64_t guest_time_us) {
    if (!state.timeline_anchored || guest_time_us <= state.guest_anchor_us) return 0u;
    const std::uint64_t delta = guest_time_us - state.guest_anchor_us;
    return (delta * kSampleRate + 500000u) / 1000000u;
}

void reset_channel_locked(AudioState &state, std::uint32_t channel) {
    if (channel >= state.channels.size()) return;
    state.channels[channel] = ChannelStream{};
}

void queue_one_block(AudioState &state) {
    PcmBlock samples{};
    for (std::size_t frame = 0u; frame < kBlockFrames; ++frame) {
        const std::size_t slot =
            static_cast<std::size_t>((state.output_frame + frame) % kRingFrames) * kOutputChannels;
        for (std::size_t channel = 0u; channel < kOutputChannels; ++channel) {
            samples[frame * kOutputChannels + channel] = static_cast<std::int16_t>(
                std::clamp(state.ring[slot + channel], -32768, 32767));
            state.ring[slot + channel] = 0;
        }
    }

    if (state.wav_capture.is_open()) {
        state.wav_capture.write(reinterpret_cast<const char *>(samples.data()),
                                static_cast<std::streamsize>(samples.size() * sizeof(std::int16_t)));
        if (state.wav_capture) state.wav_frames += kBlockFrames;
    }

    state.writer.push_block(samples);
    state.output_frame += kBlockFrames;
}

void advance_locked(AudioState &state, std::uint64_t guest_time_us) {
    if (!state.timeline_anchored || !state.opened) return;
    const bool want_muted = g_d76_audio_focus_muted.load(std::memory_order_acquire);
    if (want_muted) {
        if (!state.focus_muted_active) {
            state.focus_muted_active = true;
            state.writer.request_flush();
            std::fill(state.ring.begin(), state.ring.end(), 0);
        }
        const std::uint64_t guest_frame = guest_frame_for(state, guest_time_us);
        const std::uint64_t sealed_frame = guest_frame > kMixSafetyFrames
            ? guest_frame - kMixSafetyFrames : 0u;
        if (sealed_frame > state.output_frame) state.output_frame = sealed_frame;
        return;
    }
    if (state.focus_muted_active) {
        state.focus_muted_active = false;
        std::fill(state.ring.begin(), state.ring.end(), 0);
        state.output_frame = guest_frame_for(state, guest_time_us);
        for (std::uint32_t ch = 0u; ch < kGuestChannels; ++ch)
            reset_channel_locked(state, ch);
        return;
    }

    const std::size_t outstanding = state.writer.outstanding_estimate.load(std::memory_order_acquire);
    const bool playback_started = state.writer.playback_started.load(std::memory_order_acquire);
    const std::uint64_t guest_frame = guest_frame_for(state, guest_time_us);
    const std::uint64_t safety_frames = playback_started && outstanding <= 2u
        ? 0u : kMixSafetyFrames;
    const std::uint64_t sealed_frame = guest_frame > safety_frames
        ? guest_frame - safety_frames : 0u;
    std::size_t emitted = 0u;
    while (sealed_frame >= state.output_frame + kBlockFrames && emitted < kMaxPendingBlocks) {
        queue_one_block(state);
        ++emitted;
    }
    // If guest time jumped very far forward (e.g. pause/breakpoint), skip the
    // stale gap instead of filling the worker queue with seconds of silence.
    if (sealed_frame >= state.output_frame + kBlockFrames) {
        const std::uint64_t skip_blocks = (sealed_frame - state.output_frame) / kBlockFrames;
        state.output_frame += skip_blocks * kBlockFrames;
        std::fill(state.ring.begin(), state.ring.end(), 0);
    }
}

} // namespace

bool audio_output_enabled() {
    static const bool enabled = [] {
        if (const char *text = std::getenv("PSPRECOMP_AUDIO"))
            return *text != '\0' && std::string(text) != "0";
        const VcsConfiguration &configuration = vcs_configuration();
        return !configuration.initialized || configuration.audio.enabled;
    }();
    return enabled;
}

void audio_output_submit(std::span<const std::int16_t> pcm, std::uint32_t frames,
                         bool stereo, std::uint32_t left, std::uint32_t right,
                         std::uint32_t source_rate, std::uint32_t channel,
                         std::uint64_t guest_time_us) {
    if (!audio_output_enabled() || frames == 0u || channel >= kGuestChannels) return;
    if (source_rate == 0u) source_rate = kSampleRate;
    const std::size_t needed = static_cast<std::size_t>(frames) * (stereo ? 2u : 1u);
    if (pcm.size() < needed) return;
    const bool measure_submit = summary_diagnostics_enabled();
    const auto submit_started = measure_submit
        ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{};

    AudioState &state = audio_state();
    std::lock_guard<std::mutex> guard(state.mutex);
    if (!ensure_device(state)) return;

    if (!state.timeline_anchored) {
        state.guest_anchor_us = guest_time_us;
        state.timeline_anchored = true;
        state.output_frame = 0u;
    }

    const std::uint64_t advance_us = state.has_advance
        ? std::min(guest_time_us, state.last_advance_guest_us) : guest_time_us;
    advance_locked(state, advance_us);
    if (state.focus_muted_active) return;

    ChannelStream &stream = state.channels[channel];
    const std::uint64_t scheduled = guest_frame_for(state, guest_time_us);
    const auto distance = [](std::uint64_t a, std::uint64_t b) {
        return a > b ? a - b : b - a;
    };
    const bool format_changed = stream.active &&
        (stream.source_rate != source_rate || stream.stereo != stereo);
    const bool discontinuity = stream.active &&
        distance(stream.cursor, scheduled) > kChannelDiscontinuityFrames;
    const std::uint64_t previous_cursor = stream.cursor;
    if (!stream.active || format_changed || discontinuity) {
        stream = ChannelStream{};
        stream.active = true;
        stream.source_rate = source_rate;
        stream.stereo = stereo;
        stream.resampler.reset(source_rate, stereo);
        stream.cursor = std::max(scheduled, state.output_frame);
        if (discontinuity) ++state.timeline_resyncs;
        if (diagnostics_enabled() && discontinuity)
            std::cerr << "[audio-host] channel " << channel << " timeline resync old="
                      << previous_cursor << " scheduled=" << scheduled << "\n";
    }

    if (stream.cursor < state.output_frame) {
        state.late_frames_dropped += state.output_frame - stream.cursor;
        stream.cursor = state.output_frame;
        stream.resampler.reset(source_rate, stereo);
    }

    const std::uint32_t master = vcs_configuration().audio.volume;
    const std::int64_t left_gain = (static_cast<std::int64_t>(left) * master) / 100;
    const std::int64_t right_gain = (static_cast<std::int64_t>(right) * master) / 100;
    const std::uint64_t ring_limit = state.output_frame + kRingFrames - kBlockFrames;

    stream.resampler.process(pcm, frames, stereo, source_rate,
        [&](std::int16_t source_left, std::int16_t source_right) {
            if (stream.cursor >= ring_limit) {
                ++state.overrun_frames_dropped;
                ++stream.cursor;
                return;
            }
            const std::size_t slot =
                static_cast<std::size_t>(stream.cursor % kRingFrames) * kOutputChannels;
            const std::int64_t mixed_left =
                (static_cast<std::int64_t>(source_left) * left_gain) >> 15;
            const std::int64_t mixed_right =
                (static_cast<std::int64_t>(source_right) * right_gain) >> 15;
            state.ring[slot] += static_cast<std::int32_t>(std::clamp<std::int64_t>(
                mixed_left, std::numeric_limits<std::int32_t>::min(),
                std::numeric_limits<std::int32_t>::max()));
            state.ring[slot + 1u] += static_cast<std::int32_t>(std::clamp<std::int64_t>(
                mixed_right, std::numeric_limits<std::int32_t>::min(),
                std::numeric_limits<std::int32_t>::max()));
            ++stream.cursor;
        });

    stream.last_guest_time_us = guest_time_us;
    advance_locked(state, advance_us);
    if (measure_submit) {
        const std::uint64_t submit_ns = static_cast<std::uint64_t>(
            std::chrono::duration_cast<std::chrono::nanoseconds>(
                std::chrono::steady_clock::now() - submit_started).count());
        ++state.submit_calls;
        state.submit_cpu_ns += submit_ns;
        state.submit_cpu_max_ns = std::max(state.submit_cpu_max_ns, submit_ns);
    }
}

void audio_output_advance(std::uint64_t guest_time_us) {
    if (!audio_output_enabled()) return;
    AudioState &state = audio_state();
    std::lock_guard<std::mutex> guard(state.mutex);
    state.last_advance_guest_us = state.has_advance
        ? std::max(state.last_advance_guest_us, guest_time_us) : guest_time_us;
    state.has_advance = true;
    if (!state.opened) return;
    advance_locked(state, guest_time_us);
    if (summary_diagnostics_enabled() &&
        (state.last_summary_guest_us == 0u ||
         guest_time_us - state.last_summary_guest_us >= 2'000'000u)) {
        const std::uint64_t guest_frame = guest_frame_for(state, guest_time_us);
        const std::size_t outstanding = state.writer.outstanding_estimate.load(std::memory_order_acquire);
        const std::uint64_t average_submit_us = state.submit_calls == 0u ? 0u
            : state.submit_cpu_ns / state.submit_calls / 1000u;
        std::ostringstream line;
        line << "[audio-summary] guest_us=" << guest_time_us
             << " guest_frame=" << guest_frame
             << " output_frame=" << state.output_frame
             << " outstanding_blocks=" << outstanding
             << " playback=" << state.writer.playback_started.load(std::memory_order_acquire)
             << " recovering=" << state.writer.recovering_from_underrun.load(std::memory_order_acquire)
             << " underrun_rebuffers=" << state.writer.underrun_rebuffers.load(std::memory_order_relaxed)
             << " resyncs=" << state.timeline_resyncs
             << " late_frames=" << state.late_frames_dropped
             << " overrun_frames=" << state.overrun_frames_dropped
             << " submit_calls=" << state.submit_calls
             << " submit_avg_us=" << average_submit_us
             << " submit_max_us=" << state.submit_cpu_max_ns / 1000u << "\n";
        std::cerr << line.str();
        if (state.diagnostics_log) {
            state.diagnostics_log << line.str();
            state.diagnostics_log.flush();
        }
        state.last_summary_guest_us = guest_time_us;
    }
}

void audio_output_reset_channel(std::uint32_t channel) {
    AudioState &state = audio_state();
    std::lock_guard<std::mutex> guard(state.mutex);
    reset_channel_locked(state, channel);
}

void d76_audio_set_focus_muted(bool muted) noexcept {
    g_d76_audio_focus_muted.store(muted, std::memory_order_release);
}

void audio_output_shutdown() {
    AudioState &state = audio_state();
    {
        std::lock_guard<std::mutex> guard(state.mutex);
        if (!state.opened) return;
    }
    state.writer.stop();
    std::lock_guard<std::mutex> guard(state.mutex);
    close_wav_capture(state);
    if (state.diagnostics_log.is_open()) state.diagnostics_log.close();

    state.opened = false;
    state.ring.clear();
    state.timeline_anchored = false;
    state.last_advance_guest_us = 0u;
    state.has_advance = false;
    state.focus_muted_active = false;
    state.output_frame = 0u;
    state.last_summary_guest_us = 0u;
    for (std::uint32_t channel = 0u; channel < kGuestChannels; ++channel)
        reset_channel_locked(state, channel);

    if (diagnostics_enabled() && (state.late_frames_dropped != 0u || state.overrun_frames_dropped != 0u)) {
        std::cerr << "[audio-host] shutdown late_frames=" << state.late_frames_dropped
                  << " overrun_frames=" << state.overrun_frames_dropped << "\n";
    }
    state.late_frames_dropped = 0u;
    state.overrun_frames_dropped = 0u;
}

} // namespace vcs

#else

namespace vcs {

bool audio_output_enabled() { return false; }
void audio_output_submit(std::span<const std::int16_t>, std::uint32_t, bool,
                         std::uint32_t, std::uint32_t, std::uint32_t, std::uint32_t,
                         std::uint64_t) {}
void audio_output_advance(std::uint64_t) {}
void audio_output_reset_channel(std::uint32_t) {}
void d76_audio_set_focus_muted(bool) noexcept {}
void audio_output_shutdown() {}

} // namespace vcs

#endif
