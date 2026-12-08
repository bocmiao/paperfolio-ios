#include "QRCodeText.h"
#include "qrcodegen.h"

size_t paperfolio_qr_buffer_size(void) {
    return qrcodegen_BUFFER_LEN_MAX;
}

bool paperfolio_qr_encode(const char *text, size_t length, uint8_t *result) {
    uint8_t scratch[qrcodegen_BUFFER_LEN_MAX];
    bool needsByteECI = false;
    for (size_t i = 0; i < length; i++) {
        if ((unsigned char)text[i] >= 128 || text[i] == '\0') {
            needsByteECI = true;
            break;
        }
    }
    if (!needsByteECI) {
        return qrcodegen_encodeText(text, scratch, result, qrcodegen_Ecc_MEDIUM,
            qrcodegen_VERSION_MIN, qrcodegen_VERSION_MAX, qrcodegen_Mask_AUTO, true);
    }
    if (length > sizeof scratch) { return false; }
    // ECI assignment 26 makes UTF-8 explicit to readers. Keep embedded NUL bytes intact.
    uint8_t eci[3];
    struct qrcodegen_Segment segments[] = {
        qrcodegen_makeEci(26, eci),
        qrcodegen_makeBytes((const uint8_t *)text, length, scratch)
    };
    return qrcodegen_encodeSegments(segments, 2, qrcodegen_Ecc_MEDIUM, scratch, result);
}
