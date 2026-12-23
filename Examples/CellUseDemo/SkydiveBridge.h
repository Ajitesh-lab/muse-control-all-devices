#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Fixed app choices only, served by the current paired screenshot loop.
uint64_t skydive_launch_begin(uint32_t target);
// Apps this phone reports as installed, one "bundle<tab>name" per line. Returns the size needed.
size_t skydive_apps_copy(uint8_t *buffer, size_t capacity);
// Opens an app from that list only.
uint64_t skydive_launch_bundle(const uint8_t *bundle, size_t length);
// Opens Messages with an "sms:" link. It never sends anything.
uint64_t skydive_open_message(const uint8_t *link, size_t length);
int32_t skydive_launch_poll(uint64_t request, bool clear);
bool skydive_launch_available(void);
int32_t skydive_launch_ms(uint64_t request, bool service);
