#pragma once
#include <stddef.h>
#include <stdint.h>

// Flattened FBX geometry: every triangle corner has its own position/normal/UV,
// already transformed to world space (right-handed, Y up). UV v = 0 is the TOP.
typedef struct pp_fbx_result {
    float *positions;     // 9 floats per triangle
    float *normals;       // 9 floats per triangle
    float *uvs;           // 6 floats per triangle
    uint32_t *materials;  // 1 material slot per triangle
    uint8_t *quad_start;
    size_t triangle_count;
    char **material_names;
    size_t material_count;
    int has_uvs;
    char error[512];
} pp_fbx_result;

// Returns 1 on success. On failure, `error` holds a message.
int pp_fbx_load(const void *data, size_t size, pp_fbx_result *out);
void pp_fbx_free(pp_fbx_result *result);
