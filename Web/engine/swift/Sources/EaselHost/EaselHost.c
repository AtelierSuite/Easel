#include "EaselHost.h"

#if !defined(__wasm__)

static easel_host_text_function host_text;
static easel_host_result_function host_result;

void easel_host_install(easel_host_text_function text, easel_host_result_function result) {
    host_text = text;
    host_result = result;
}

int32_t easel_host_text(const uint8_t *request, int32_t length) {
    return host_text ? host_text(request, length) : -1;
}

void easel_host_result(uint8_t *destination) {
    if (host_result) host_result(destination);
}

#endif
