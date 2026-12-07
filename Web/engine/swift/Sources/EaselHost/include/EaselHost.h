#ifndef EASEL_HOST_H
#define EASEL_HOST_H

#include <stdint.h>

// What the engine asks of the app it runs in: setting type, which only the
// host's text system can do (Web/engine/text.js on the web, TextHost.cs on
// Windows). A request is UTF-8 JSON; the call returns the length of its
// answer, which easel_host_result then copies out, or a negative number when
// the host can't answer.

#if defined(__wasm__)

__attribute__((import_module("easel"), import_name("text")))
int32_t easel_host_text(const uint8_t *request, int32_t length);

__attribute__((import_module("easel"), import_name("result")))
void easel_host_result(uint8_t *destination);

#else

typedef int32_t (*easel_host_text_function)(const uint8_t *request, int32_t length);
typedef void (*easel_host_result_function)(uint8_t *destination);

// Elsewhere the host hands the engine its two functions when it starts.
void easel_host_install(easel_host_text_function text, easel_host_result_function result);
int32_t easel_host_text(const uint8_t *request, int32_t length);
void easel_host_result(uint8_t *destination);

#endif

#endif
