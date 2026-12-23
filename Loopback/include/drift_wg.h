#pragma once
#include <stdint.h>

/// Both keys are 32 bytes. Returns 0 when running; calling it again is harmless.
int32_t drift_wg_start(const uint8_t *private_key, const uint8_t *client_public_key, uint16_t port);

/// 1 if the WireGuard app has connected recently.
int32_t drift_wg_connected(void);
