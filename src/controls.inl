// Driver '76 native PC keyboard and mouse layout:
// W accelerates (Cross) and moves forward, S brakes/reverses (Square) and moves
// backward (hold Left Shift/Alt on foot to walk backward without Square),
// A/D steer and move laterally, Space is handbrake (Circle), F/E enter/exit
// vehicles (Triangle), LMB fires (R), RMB locks on/aims (L), Enter confirms in
// menus (Cross), Backspace cancels (Circle), and Esc pauses/skips (Start).
constexpr KeyBinding kKeyBindings[] = {
    {VK_SPACE, kPspCircle},
    {'F', kPspTriangle},
    {'E', kPspTriangle},
    {'R', kPspSquare},
    {'Q', kPspLeft},
    {'X', kPspRight},
    {'H', kPspCross | kPspCircle},
    {'C', kPspDown},
    {'V', kPspUp},
    {'M', kPspSelect},
    {VK_TAB, kPspSelect},
    {VK_RETURN, kPspCross},
    {VK_BACK, kPspCircle},
    {VK_UP, kPspUp},
    {VK_DOWN, kPspDown},
    {VK_LEFT, kPspLeft},
    {VK_RIGHT, kPspRight},
    {VK_ESCAPE, kPspStart},
};

constexpr KeyBinding kMouseBindings[] = {
    {VK_LBUTTON, kPspRTrigger},
    {VK_RBUTTON, kPspLTrigger},
    {VK_MBUTTON, kPspDown},
};
