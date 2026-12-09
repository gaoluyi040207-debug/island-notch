#ifndef ISLAND_SMC_H
#define ISLAND_SMC_H

#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include <stdbool.h>

/// Minimal access to the System Management Controller (fans, temperatures, power).
/// Reading works for any user; writing needs root.

/// Opens the AppleSMC service. Returns 0 on failure.
io_connect_t smc_open(void);
void smc_close(io_connect_t conn);

/// Reads a key and decodes it to a number (flt, ui8/16/32, sp78, fpe2, flag, si8/16).
/// Returns false if the key does not exist or its type is not numeric.
bool smc_read_number(io_connect_t conn, const char *key, double *out);

/// Raw read. `type` receives the four-char type code as a string ("flt ").
bool smc_read_raw(io_connect_t conn, const char *key, char type[5], uint8_t bytes[32], uint32_t *size);

/// Writes a number using the key's own type (flt or ui8 / fpe2). Root only.
bool smc_write_number(io_connect_t conn, const char *key, double value);

/// Number of keys the SMC exposes, and the key at an index (out = 4 chars + NUL).
uint32_t smc_key_count(io_connect_t conn);
bool smc_key_at(io_connect_t conn, uint32_t index, char out[5]);

#endif
