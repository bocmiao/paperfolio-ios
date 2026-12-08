#ifndef PAPERFOLIO_QR_TEXT_H
#define PAPERFOLIO_QR_TEXT_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

size_t paperfolio_qr_buffer_size(void);
// text has length bytes followed by a NUL. result has paperfolio_qr_buffer_size() bytes.
bool paperfolio_qr_encode(const char *text, size_t length, uint8_t *result);
#endif
