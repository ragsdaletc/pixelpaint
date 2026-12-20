#include "pp_geometry.h"
#include <manifold/manifold.h>
#include <algorithm>
#include <cmath>
#include <memory>

using manifold::Manifold;
using manifold::MeshGL;

static Manifold solid(PPGeometry source) {
    MeshGL mesh;
    mesh.numProp = 9;
    mesh.vertProperties.assign(source.vertices,source.vertices+9*source.vertexCount);
    mesh.triVerts.assign(source.indices,source.indices+source.indexCount);
    mesh.Merge();
    return Manifold(mesh);
}

static int32_t output(const MeshGL& mesh, PPGeometry* result) {
    if (mesh.triVerts.empty()) return 2;
    if (mesh.numProp != 9 || mesh.triVerts.size()>1500000 || mesh.NumVert()>1000000) return 3;
    auto v = std::make_unique<float[]>(mesh.vertProperties.size());
    auto i = std::make_unique<uint32_t[]>(mesh.triVerts.size());
    std::copy(mesh.vertProperties.begin(),mesh.vertProperties.end(),v.get());
    std::copy(mesh.triVerts.begin(),mesh.triVerts.end(),i.get());
    *result = {v.release(),i.release(),int32_t(mesh.NumVert()),int32_t(mesh.triVerts.size())};
    return 0;
}

int32_t pp_boolean(PPGeometry a, PPGeometry b, int32_t operation, PPGeometry *result) {
    try {
        const auto x = solid(a), y = solid(b);
        if (x.Status()!=Manifold::Error::NoError || y.Status()!=Manifold::Error::NoError ||
            x.Volume()<=0 || y.Volume()<=0) return 1;
        auto z = operation==0 ? x-y : (operation==1 ? x+y : x^y);
        if (z.Status()!=Manifold::Error::NoError) return 1;
        if (z.IsEmpty()) return 2;
        if (z.NumTri()>500000) return 3;
        return output(z.GetMeshGL(0),result);
    } catch (...) { return 1; }
}

void pp_release_geometry(PPGeometry result) {
    delete[] result.vertices;
    delete[] result.indices;
}
