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

#include "meshoptimizer.h"
int32_t pp_decimate(PPGeometry input, float ratio, int32_t lockBorder, PPGeometry *result) {
    try {
        if (!(ratio > 0 && ratio <= 1)) return 1;
        MeshGL reduced;
        reduced.numProp = 9;
        const float weights[] = {0.25f,0.25f,0.25f,1,1};
        std::vector<uint32_t> remap(input.vertexCount,UINT32_MAX);
        // A source vertex belongs to one material. Separate batches keep material edges intact.
        for (int first=0; first<input.indexCount;) {
            int end = first+3;
            const float slot = input.vertices[9*input.indices[first]+8];
            while (end<input.indexCount && input.vertices[9*input.indices[end]+8]==slot) end+=3;
            const int size = end-first;
            std::vector<uint32_t> ids(size);
            const size_t target = 3*std::max(1,int(std::round(size/3*ratio)));
            const unsigned flags = lockBorder || size<input.indexCount ? meshopt_SimplifyLockBorder : 0;
            const size_t count = meshopt_simplifyWithAttributes(ids.data(),input.indices+first,size,
                input.vertices,input.vertexCount,9*sizeof(float),input.vertices+3,9*sizeof(float),
                weights,5,nullptr,target,1.f,flags,nullptr);
            if (!count) return 2;
            for (size_t i=0;i<count;++i) {
                auto &id = remap[ids[i]];
                if (id == UINT32_MAX) {
                    id = reduced.NumVert();
                    const auto p = input.vertices+9*ids[i];
                    reduced.vertProperties.insert(reduced.vertProperties.end(),p,p+9);
                }
                reduced.triVerts.push_back(id);
            }
            first=end;
        }
        return output(reduced,result);
    } catch (...) { return 1; }
}
