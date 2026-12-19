#include "pp_fbx.h"
#include "ufbx.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

static char *pp_copy_string(const char *s, size_t n) {
    char *r = (char *)malloc(n + 1);
    if (!r) return NULL;
    memcpy(r, s, n);
    r[n] = 0;
    return r;
}

static uint32_t pp_add_material(pp_fbx_result *out, const char *name, size_t len) {
    out->material_names[out->material_count] = pp_copy_string(name, len);
    return (uint32_t)out->material_count++;
}

int pp_fbx_load(const void *data, size_t size, pp_fbx_result *out) {
    memset(out, 0, sizeof(*out));

    ufbx_load_opts opts;
    memset(&opts, 0, sizeof(opts));
    opts.target_axes = ufbx_axes_right_handed_y_up;
    opts.generate_missing_normals = true;

    ufbx_error error;
    ufbx_scene *scene = ufbx_load_memory(data, size, &opts, &error);
    if (!scene) {
        ufbx_format_error(out->error, sizeof(out->error), &error);
        return 0;
    }

    // Count triangles across every node that has a mesh.
    size_t total = 0;
    for (size_t i = 0; i < scene->nodes.count; i++) {
        ufbx_mesh *mesh = scene->nodes.data[i]->mesh;
        if (!mesh) continue;
        for (size_t f = 0; f < mesh->faces.count; f++) {
            uint32_t n = mesh->faces.data[f].num_indices;
            if (n >= 3) total += n - 2;
        }
    }
    if (total == 0) {
        strncpy(out->error, "The FBX file contains no polygon meshes.", sizeof(out->error) - 1);
        ufbx_free_scene(scene);
        return 0;
    }

    out->positions = (float *)malloc(total * 9 * sizeof(float));
    out->normals = (float *)malloc(total * 9 * sizeof(float));
    out->uvs = (float *)malloc(total * 6 * sizeof(float));
    out->materials = (uint32_t *)malloc(total * sizeof(uint32_t));
    out->quad_start = (uint8_t *)calloc(total, 1);
    out->material_names = (char **)calloc(scene->materials.count + 1, sizeof(char *));
    int *slot_of = (int *)malloc((scene->materials.count + 1) * sizeof(int));
    if (!out->positions || !out->normals || !out->uvs || !out->materials || !out->quad_start || !out->material_names || !slot_of) {
        strncpy(out->error, "Out of memory while reading the FBX file.", sizeof(out->error) - 1);
        free(slot_of);
        ufbx_free_scene(scene);
        pp_fbx_free(out);
        return 0;
    }
    for (size_t i = 0; i <= scene->materials.count; i++) slot_of[i] = -1;
    int default_slot = -1;

    uint32_t *tri = NULL;
    size_t tri_cap = 0;
    size_t t_out = 0;

    for (size_t i = 0; i < scene->nodes.count; i++) {
        ufbx_node *node = scene->nodes.data[i];
        ufbx_mesh *mesh = node->mesh;
        if (!mesh) continue;
        if (mesh->vertex_uv.exists) out->has_uvs = 1;

        ufbx_matrix m = node->geometry_to_world;
        ufbx_matrix nm = ufbx_matrix_for_normals(&m);

        size_t need = mesh->max_face_triangles * 3;
        if (need > tri_cap) {
            uint32_t *grown = (uint32_t *)realloc(tri, need * sizeof(uint32_t));
            if (!grown) continue;
            tri = grown;
            tri_cap = need;
        }

        for (size_t f = 0; f < mesh->faces.count; f++) {
            ufbx_face face = mesh->faces.data[f];
            if (face.num_indices < 3) continue;

            // Material slot for this face.
            ufbx_material *mat = NULL;
            if (f < mesh->face_material.count) {
                uint32_t mi = mesh->face_material.data[f];
                if (mi < mesh->materials.count) mat = mesh->materials.data[mi];
            }
            uint32_t slot;
            if (mat && mat->typed_id < scene->materials.count) {
                if (slot_of[mat->typed_id] < 0) {
                    const char *name = mat->name.length > 0 ? mat->name.data : "Material";
                    size_t len = mat->name.length > 0 ? mat->name.length : strlen("Material");
                    slot_of[mat->typed_id] = (int)pp_add_material(out, name, len);
                }
                slot = (uint32_t)slot_of[mat->typed_id];
            } else {
                if (default_slot < 0) default_slot = (int)pp_add_material(out, "Default", 7);
                slot = (uint32_t)default_slot;
            }

            uint32_t nt = ufbx_triangulate_face(tri, tri_cap, mesh, face);
            for (uint32_t t = 0; t < nt && t_out < total; t++) {
                for (int c = 0; c < 3; c++) {
                    uint32_t ix = tri[t * 3 + c];
                    size_t corner = t_out * 3 + (size_t)c;

                    ufbx_vec3 p = mesh->vertex_position.values.data[mesh->vertex_position.indices.data[ix]];
                    p = ufbx_transform_position(&m, p);
                    out->positions[corner * 3 + 0] = (float)p.x;
                    out->positions[corner * 3 + 1] = (float)p.y;
                    out->positions[corner * 3 + 2] = (float)p.z;

                    float nx = 0, ny = 0, nz = 0;
                    if (mesh->vertex_normal.exists) {
                        ufbx_vec3 n = mesh->vertex_normal.values.data[mesh->vertex_normal.indices.data[ix]];
                        n = ufbx_transform_direction(&nm, n);
                        double len = sqrt(n.x * n.x + n.y * n.y + n.z * n.z);
                        if (len > 1e-12) {
                            nx = (float)(n.x / len);
                            ny = (float)(n.y / len);
                            nz = (float)(n.z / len);
                        }
                    }
                    out->normals[corner * 3 + 0] = nx;
                    out->normals[corner * 3 + 1] = ny;
                    out->normals[corner * 3 + 2] = nz;

                    float u = 0, v = 0;
                    if (mesh->vertex_uv.exists) {
                        ufbx_vec2 uv = mesh->vertex_uv.values.data[mesh->vertex_uv.indices.data[ix]];
                        u = (float)uv.x;
                        v = 1.0f - (float)uv.y; // FBX has v = 0 at the bottom
                    }
                    out->uvs[corner * 2 + 0] = u;
                    out->uvs[corner * 2 + 1] = v;
                }
                out->materials[t_out] = slot;
                out->quad_start[t_out] = face.num_indices == 4 && nt == 2 && t == 0;
                t_out++;
            }
        }
    }

    out->triangle_count = t_out;
    free(tri);
    free(slot_of);
    ufbx_free_scene(scene);
    return 1;
}

void pp_fbx_free(pp_fbx_result *r) {
    free(r->positions);
    free(r->normals);
    free(r->uvs);
    free(r->materials);
    free(r->quad_start);
    if (r->material_names) {
        for (size_t i = 0; i < r->material_count; i++) free(r->material_names[i]);
        free(r->material_names);
    }
    r->positions = NULL;
    r->normals = NULL;
    r->uvs = NULL;
    r->materials = NULL;
    r->quad_start = NULL;
    r->material_names = NULL;
    r->material_count = 0;
    r->triangle_count = 0;
}
