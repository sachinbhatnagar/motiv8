// C surface of the DeepFilterNet 3 denoiser in motiv8-ffi (see src/denoise.rs).
// Mono, 48 kHz, float32, one hop (480 frames) per m8dn_process call.
#pragma once
#include <stddef.h>

typedef struct M8Denoiser M8Denoiser;

// model: path to DeepFilterNet3_onnx.tar.gz. Returns NULL if it can't be loaded.
M8Denoiser *m8dn_new(const char *model);
size_t m8dn_hop_size(const M8Denoiser *dn);
void m8dn_set_attenuation(const M8Denoiser *dn, float db);
int m8dn_process(M8Denoiser *dn, const float *input, float *output);
void m8dn_free(M8Denoiser *dn);
