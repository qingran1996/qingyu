#include <stddef.h>
#include <stdint.h>

// Unary, authenticated emulator clipboard call. Returns -1 on transport or RPC failure.
int clipboard_call(uint16_t port, const char *token, int writing,
                   const uint8_t *request, size_t length, uint8_t *response, size_t capacity);
