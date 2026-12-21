// WebP, still or animated, decoded to straight RGBA frames for the image module.
#include <stdlib.h>
#include <string.h>
#include "src/webp/decode.h"
#include "src/webp/demux.h"

// Decodes `data` into `*pixels`, frame after frame of `*w` × `*h` RGBA, and each frame's
// time in `*delays` (ms); `*plays` is how often an animation plays, 0 on and on. Returns how
// many frames, 0 if it is not a WebP it can read, -1 when out of memory. Free both with
// zui_webp_free.
int zui_webp_decode(const uint8_t* data, size_t size, int* w, int* h, uint8_t** pixels, int** delays, int* plays) {
  WebPBitstreamFeatures f;
  *pixels = NULL;
  *delays = NULL;
  *plays = 0;
  if (WebPGetFeatures(data, size, &f) != VP8_STATUS_OK) return 0;
  if (!f.has_animation) {
    uint8_t* px = WebPDecodeRGBA(data, size, w, h);
    if (!px) return 0;
    size_t n = (size_t)*w * (size_t)*h * 4;
    *pixels = (uint8_t*)malloc(n);
    *delays = (int*)malloc(sizeof(int));
    if (!*pixels || !*delays) {
      WebPFree(px);
      free(*pixels);
      free(*delays);
      // The caller frees what these point at: nothing, now.
      *pixels = NULL;
      *delays = NULL;
      return -1;
    }
    memcpy(*pixels, px, n);
    (*delays)[0] = 0;
    WebPFree(px);
    return 1;
  }
  WebPData in = {data, size};
  WebPAnimDecoderOptions opts;
  if (!WebPAnimDecoderOptionsInit(&opts)) return 0;
  opts.color_mode = MODE_RGBA;
  opts.use_threads = 0;
  WebPAnimDecoder* dec = WebPAnimDecoderNew(&in, &opts);
  if (!dec) return 0;
  WebPAnimInfo info;
  if (!WebPAnimDecoderGetInfo(dec, &info) || info.frame_count == 0) {
    WebPAnimDecoderDelete(dec);
    return 0;
  }
  // Every frame is kept whole: refuse what would not fit in 512 MB, or overflow on the way.
  const size_t limit = (size_t)512 << 20;
  if (info.canvas_width > 16384 || info.canvas_height > 16384) {
    WebPAnimDecoderDelete(dec);
    return 0;
  }
  size_t n = (size_t)info.canvas_width * info.canvas_height * 4;
  if (n == 0 || info.frame_count > limit / n) {
    WebPAnimDecoderDelete(dec);
    return 0;
  }
  *pixels = (uint8_t*)malloc(n * info.frame_count);
  *delays = (int*)malloc(sizeof(int) * info.frame_count);
  if (!*pixels || !*delays) {
    free(*pixels);
    free(*delays);
    *pixels = NULL;
    *delays = NULL;
    WebPAnimDecoderDelete(dec);
    return -1;
  }
  int count = 0;
  int last = 0;
  while (WebPAnimDecoderHasMoreFrames(dec) && count < (int)info.frame_count) {
    uint8_t* buf;
    int ts;
    if (!WebPAnimDecoderGetNext(dec, &buf, &ts)) break;
    memcpy(*pixels + n * count, buf, n);
    // The times add up in an int, which a file can make wrap.
    (*delays)[count] = ts > last ? ts - last : 0;
    last = ts;
    count++;
  }
  WebPAnimDecoderDelete(dec);
  *w = (int)info.canvas_width;
  *h = (int)info.canvas_height;
  *plays = info.loop_count > 65535 ? 0 : (int)info.loop_count;
  if (count == 0) {
    free(*pixels);
    free(*delays);
    *pixels = NULL;
    *delays = NULL;
  }
  return count;
}

void zui_webp_free(void* p) { free(p); }
