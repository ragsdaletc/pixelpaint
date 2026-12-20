#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
    float *vertices;
    uint32_t *indices;
    int32_t vertexCount, indexCount;
} PPGeometry;
// Vertex layout: position, normal, UV, material. Buffers are borrowed for each call.
int32_t pp_decimate(PPGeometry input, float ratio, int32_t lockBorder, PPGeometry *result);
int32_t pp_remesh(PPGeometry input, int32_t resolution, int32_t smoothing, PPGeometry *result);
int32_t pp_boolean(PPGeometry a, PPGeometry b, int32_t operation, PPGeometry *result);
void pp_release_geometry(PPGeometry result);
#ifdef __cplusplus
}
#endif
