if (strips.merged) {
    const auto extra = strips.size - 1u;
    next_pc = (next_pc + extra * 4u) & 0x0FFFFFFFu;
    list.executed_commands += extra;
    if (ge_histogram) {
        list.histogram[kGeCommandPrimitive] += extra;
        list.primitive_commands += extra;
    }
    if (count_ge_commands) ge_commands_this_vblank += extra;
    ge_state.commands[kGeCommandPrimitive] = (op & 0xFFFF0000u) | strips.lengths[extra];
}
