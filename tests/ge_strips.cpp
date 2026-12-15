#include "../src/ge_strips.hpp"

#include <array>
#include <cassert>
#include <vector>

int main() {
    constexpr std::uint32_t strip = 0x04040000u;
    const std::uint32_t stream[] = {strip | 4u, strip | 5u, 0x04030003u, strip | 4u};
    vcs::Driver76Strips run;
    run.gather(strip | 3u, 0u, 4u, [&](auto pc, auto &op) {
        op = stream[pc / 4u];
        return true;
    });
    assert(run.size == 3 && run.vertices == 12);
    using Triangle = std::array<std::uint32_t, 3>;
    std::vector<Triangle> triangles;
    run.triangles([&](auto a, auto b, auto c) { triangles.push_back({a, b, c}); });
    const std::vector<Triangle> expected{
        {0, 1, 2}, {3, 4, 5}, {5, 4, 6}, {7, 8, 9}, {9, 8, 10}, {9, 10, 11}};
    assert(triangles == expected);

    // A stall, an incomplete strip and a state command all end the run.
    for (const auto next : {0u, strip | 2u, 0x12000121u}) {
        run.gather(strip | 3u, 0x100u, 20u, [&](auto pc, auto &op) {
            assert(pc == 0x100u);
            op = next;
            return next != 0u;
        });
        assert(run.size == 1 && run.vertices == 3);
    }

    const auto more = [=](auto, auto &op) { op = strip | 3u; return true; };
    run.gather(strip | 65532u, 0u, 10u, more);
    assert(run.size == 2 && run.vertices == 65535);
    run.gather(strip | 3u, 0u, 0u, more);
    assert(run.size == 1);
    run.gather(strip | 3u, 0u, 2u, more);
    assert(run.size == 3);
    run.gather(strip | 3u, 0u, 1000u, more);
    assert(run.size == run.lengths.size());
}
