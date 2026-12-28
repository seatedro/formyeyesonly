#include "photo_store.h"
#include "rawcore.h"

_Static_assert(sizeof(re_develop) == sizeof(rawcore_Develop), "re_develop must match rawcore_Develop");
_Static_assert(sizeof(re_shot) == sizeof(rawcore_Shot), "re_shot must match rawcore_Shot");

// The numbers to draw a photo with, for sRGB as in an export.
static inline re_develop phone_solve(rawcore_Edits edits, rawcore_Shot shot) {
    re_develop out;
    rawcore_solve(&edits, &shot, 0, (rawcore_Develop *)&out);
    return out;
}

static inline rawcore_Shot phone_shot(re_shot s) { return (rawcore_Shot){s.width, s.height, s.temperature, s.tint}; }
