#include <stddef.h>
#include <stdint.h>
typedef struct { uint16_t left; uint16_t right; } Pair;
static inline size_t pair_left_offset(void) { return offsetof(Pair, left); }
