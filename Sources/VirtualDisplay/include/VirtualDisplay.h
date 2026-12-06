#ifndef STRAIT_VIRTUAL_DISPLAY_H
#define STRAIT_VIRTUAL_DISPLAY_H

#include <stdbool.h>
#include <stdint.h>

/// Adds a virtual display of `width` x `height` points through the private CGVirtualDisplay API.
/// It lives until vd_destroy_all or process exit. Returns its display ID, 0 on failure.
uint32_t vd_create(uint32_t width, uint32_t height, double widthMM, double heightMM, const char *name);

void vd_destroy_all(void);

#endif
