// Patch Driver '76's in-memory Simulation control definitions script (loaded from
// ALL.PSP without modifying the disc file on disk):
//   - Route on-foot camera look to the PS2 right stick (-/+STICK_RIGHT_HORZ and
//     +/-STICK_RIGHT_VERT), driven by raw PC mouse deltas and gamepad right stick.
//   - Remove right-stick Y vehicle throttle/brake aliases so mouse Y never drives.
//   - Separate Vehicle_Horn onto BUTTON_LEFT_THUMB (keyboard Horn key / gamepad L3)
//     instead of Circle+Cross, so Handbrake never honks while accelerating.
//   - Map Character_Reload to BUTTON_SQUARE (R on keyboard) so W never reloads.
static void d76_patch_sim_controls_if_present(std::uint8_t *buffer, std::size_t size) {
    if (buffer == nullptr || size < 1024u) return;
    constexpr std::string_view kHeader = "# PS2 - Simulation control definitions for D4";
    constexpr std::string_view kTail   = "ACTION\tVehicle_Tank_Fire\r\n\tBUTTON\r\n\tBUTTON_RIGHT_THUMB\r\nEND";
    std::string_view view(reinterpret_cast<const char *>(buffer), size);
    const std::size_t hdr_pos = view.find(kHeader);
    if (hdr_pos == std::string_view::npos) return;
    const std::size_t tail_pos = view.find(kTail, hdr_pos);
    if (tail_pos == std::string_view::npos) return;
    const std::size_t block_end = tail_pos + kTail.size();
    const std::size_t block_len = block_end - hdr_pos;
    std::string patched(view.substr(hdr_pos, block_len));

    auto replace_once = [&](std::string_view from, std::string_view to) -> bool {
        const std::size_t pos = patched.find(from);
        if (pos == std::string::npos) return false;
        patched.replace(pos, from.size(), to);
        return true;
    };

    const bool ok =
        replace_once(
            "ACTION\tVehicle_Accelerate_Alt\r\n\tBUTTON\r\n\t+STICK_RIGHT_VERT\r\nEND",
            "ACTION\tVehicle_Accelerate_Alt\r\n\tBUTTON\r\n\tNULL\r\nEND") &&
        replace_once(
            "ACTION\tVehicle_BurnOut_Alt\r\n\tBUTTON\r\n\t+STICK_RIGHT_VERT\r\nEND",
            "ACTION\tVehicle_BurnOut_Alt\r\n\tBUTTON\r\n\tNULL\r\nEND") &&
        replace_once(
            "ACTION\tVehicle_Reverse_Alt\r\n\tBUTTON\r\n\t-STICK_RIGHT_VERT\r\nEND",
            "ACTION\tVehicle_Reverse_Alt\r\n\tBUTTON\r\n\tNULL\r\nEND") &&
        replace_once(
            "ACTION\tVehicle_Horn\r\n\tBUTTON\r\n\tBUTTON_CIRCLE\r\n\tBUTTON_CROSS\r\nEND",
            "ACTION\tVehicle_Horn\r\n\tBUTTON\r\n\tBUTTON_LEFT_THUMB\r\nEND") &&
        replace_once(
            "ACTION\tCharacter_Look_LeftRight\r\n\tAXIS\r\n\tBUTTON_SQUARE\r\n\tBUTTON_CIRCLE\r\nEND",
            "ACTION\tCharacter_Look_LeftRight\r\n\tAXIS\r\n\t-STICK_RIGHT_HORZ\r\n\t+STICK_RIGHT_HORZ\r\nEND") &&
        replace_once(
            "ACTION\tCharacter_Look_UpDown\r\n\tAXIS\r\n\tBUTTON_DPAD_UP\r\n\tBUTTON_DPAD_DOWN\r\nEND",
            "ACTION\tCharacter_Look_UpDown\r\n\tAXIS\r\n\t+STICK_RIGHT_VERT\r\n\t-STICK_RIGHT_VERT\r\nEND") &&
        replace_once(
            "ACTION\tCharacter_Reload\r\n\tBUTTON\r\n\tBUTTON_CROSS\r\nEND",
            "ACTION\tCharacter_Reload\r\n\tBUTTON\r\n\tBUTTON_SQUARE\r\nEND");

    if (!ok || patched.size() > block_len) return;
    patched.append(block_len - patched.size(), ' ');
    std::memcpy(buffer + hdr_pos, patched.data(), block_len);
}
