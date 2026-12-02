#include "RFBRenderingC.h"

// A five-bit colour at the nearest of 256 levels: value * 255 / 31, rounded.
static const uint8_t five_bits_as_eight[32] = {
      0,   8,  16,  25,  33,  41,  49,  58,
     66,  74,  82,  90,  99, 107, 115, 123,
    132, 140, 148, 156, 165, 173, 181, 189,
    197, 206, 214, 222, 230, 239, 247, 255,
};

void rfb_expand_xrgb1555_to_bgra(
    uint32_t *output,
    const uint16_t *input,
    long count)
{
    for (long index = 0; index < count; index++) {
        uint32_t pixel = input[index];
        uint32_t red = five_bits_as_eight[(pixel >> 10) & 0x1f];
        uint32_t green = five_bits_as_eight[(pixel >> 5) & 0x1f];
        uint32_t blue = five_bits_as_eight[pixel & 0x1f];
        output[index] = 0xff000000u | (red << 16) | (green << 8) | blue;
    }
}
