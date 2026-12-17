#pragma once

#include <array>
#include <cstdint>

namespace vcs {

// Driver emits long runs of independent strips, often four vertices apiece.
// Decode their contiguous vertices together, then restart winding at each PRIM.
struct Driver76Strips {
    std::array<std::uint16_t, 512> lengths;
    std::uint32_t size = 0;
    std::uint32_t vertices = 0;
    bool merged = false;

    template<class Fetch>
    void gather(std::uint32_t first, std::uint32_t next_pc, std::uint64_t remaining, Fetch fetch) {
        merged = false;
        lengths[0] = static_cast<std::uint16_t>(first);
        size = 1;
        vertices = first & 0xFFFFu;
        while (size < lengths.size() && size <= remaining) {
            std::uint32_t op;
            if (!fetch(next_pc, op) || (op >> 16) != (first >> 16)) break;
            const auto count = static_cast<std::uint16_t>(op);
            if (count < 3 || vertices + count > 0xFFFFu) break;
            lengths[size++] = count;
            vertices += count;
            next_pc = (next_pc + 4u) & 0x0FFFFFFFu;
        }
    }

    [[nodiscard]] std::uint32_t triangle_count() const noexcept {
        return vertices >= 2u * size ? (vertices - 2u * size) : 0u;
    }

    std::uint32_t *write_triangles(std::uint32_t *dst) const noexcept {
        std::uint32_t base = 0;
        for (std::uint32_t strip = 0; strip < size; ++strip) {
            const auto length = lengths[strip];
            for (std::uint32_t i = 0; i + 2 < length; ++i) {
                const auto a = base + i;
                dst[0] = a + (i & 1u);
                dst[1] = a + 1u - (i & 1u);
                dst[2] = a + 2u;
                dst += 3;
            }
            base += length;
        }
        return dst;
    }

    template<class Emit>
    void triangles(Emit emit) const {
        std::uint32_t base = 0;
        for (std::uint32_t strip = 0; strip < size; ++strip) {
            const auto length = lengths[strip];
            for (std::uint32_t i = 0; i + 2 < length; ++i) {
                const auto a = base + i;
                emit(a + (i & 1u), a + 1u - (i & 1u), a + 2u);
            }
            base += length;
        }
    }
};

} // namespace vcs
