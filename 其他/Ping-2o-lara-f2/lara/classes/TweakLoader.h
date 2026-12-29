#pragma once

#include <stdbool.h>
#include <stdint.h>

// Run on the existing Home worker. Disabled operations remove only layers
// and animation keys owned by these effects. No settings are read from disk.
bool lara_snow(bool enabled, double flakes, double speed, uint32_t rgb);
bool lara_icon_bounce(bool enabled, double lift);
bool lara_cylinder(bool enabled, double rotation, bool reverse);
