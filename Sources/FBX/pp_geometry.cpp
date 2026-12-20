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

// Rasterize signed X crossings into a padded occupancy grid. Consistent half-open
// edge ownership avoids double counting shared triangle diagonals.
int32_t pp_remesh(PPGeometry input, int32_t resolution, int32_t smoothing, PPGeometry* result) {
    using manifold::vec3;
    try {
        if (resolution<8 || resolution>64 || smoothing<0 || smoothing>4) return 3;
        auto source = solid(input);
        if (source.Status()!=Manifold::Error::NoError || source.Volume()<=0) return 1;
        const auto box = source.BoundingBox();
        const auto size = box.Size();
        const double step = std::max({size.x,size.y,size.z})/resolution;
        if (!(step>0)) return 1;
        const vec3 origin = box.min-vec3(2.5*step);
        const int n = resolution+6;
        auto index = [n](int x,int y,int z) { return x+n*(y+n*z); };
        std::vector<float> grid(n*n*n,0.f);
        const auto welded = source.GetMeshGL();
        auto point = [&](int j) {
            const float* p = welded.vertProperties.data()+welded.numProp*welded.triVerts[j];
            return (vec3(p[0],p[1],p[2])-origin)/step;
        };
        auto edge = [](vec3 a,vec3 b,double y,double z) {
            const bool reverse = b.y<a.y || (a.y==b.y && b.z<a.z);
            if (reverse) std::swap(a,b);
            const double d = (b.y-a.y)*(z-a.z)-(b.z-a.z)*(y-a.y);
            return reverse ? -d : d;
        };
        auto inside = [](double d,vec3 a,vec3 b) {
            return d>0 || (d==0 && (b.y>a.y || (b.y==a.y && b.z>a.z)));
        };
        int budget = 25000000;
        for (int i=0;i<int(welded.triVerts.size());i+=3) {
            auto a=point(i), b=point(i+1), c=point(i+2);
            double area=edge(a,b,c.y,c.z);
            if (std::abs(area)<1e-12) continue;
            const float sign=area<0 ? 1.f : -1.f;
            if (area<0) { std::swap(b,c); area=-area; }
            const int y0=int(std::ceil(std::min({a.y,b.y,c.y}))), y1=int(std::max({a.y,b.y,c.y}));
            const int z0=int(std::ceil(std::min({a.z,b.z,c.z}))), z1=int(std::max({a.z,b.z,c.z}));
            if (y0<0 || z0<0 || y1>=n || z1>=n) return 1;
            budget-=(y1-y0+1)*(z1-z0+1);
            if (budget<0) return 3;
            for (int z=z0;z<=z1;z++) for (int y=y0;y<=y1;y++) {
                double u=edge(b,c,y,z), v=edge(c,a,y,z), w=edge(a,b,y,z);
                if (!inside(u,b,c) || !inside(v,c,a) || !inside(w,a,b)) continue;
                int x=int(std::ceil((a.x*u+b.x*v+c.x*w)/area));
                if (x>=0 && x<n) grid[index(x,y,z)]+=sign;
            }
        }
        for (int i=0;i<n*n*n;i+=n) {
            float depth=0;
            for (int x=0;x<n;x++) {
                depth+=grid[i+x];
                grid[i+x]=depth>0 ? 1.f : -1.f;
            }
            if (depth!=0) return 1;
        }
        for (int pass=0;pass<smoothing;pass++) {
            auto old=grid;
            for (int z=1;z<n-1;z++) for (int y=1;y<n-1;y++) for (int x=1;x<n-1;x++) {
                const int k=index(x,y,z);
                grid[k]=(2*old[k]+old[k-1]+old[k+1]+old[k-n]+old[k+n]+old[k-n*n]+old[k+n*n])/8;
            }
        }
        auto field=[&](vec3 p) {
            vec3 q=(p-origin)/step;
            int x=int(std::floor(q.x)),y=int(std::floor(q.y)),z=int(std::floor(q.z));
            if (x<0 || y<0 || z<0 || x>=n-1 || y>=n-1 || z>=n-1) return -1.;
            double value=0;
            for (int i=0;i<2;i++) for(int j=0;j<2;j++) for(int k=0;k<2;k++) {
                value+=grid[index(x+i,y+j,z+k)]*(1-std::abs(q.x-x-i))*
                    (1-std::abs(q.y-y-j))*(1-std::abs(q.z-z-k));
            }
            return value;
        };
        auto surface=Manifold::LevelSet(field,{origin,origin+vec3((n-1)*step)},step);
        if (surface.Status()!=Manifold::Error::NoError) return 1;
        if (surface.IsEmpty()) return 2;
        if (surface.NumTri()>250000) return 3;
        auto raw=surface.CalculateNormals(0,65).GetMeshGL(0);
        if (raw.numProp!=6) return 1;
        MeshGL mesh;
        mesh.numProp=9;
        mesh.triVerts=std::move(raw.triVerts);
        for(size_t i=0;i<raw.vertProperties.size();i+=6) {
            auto p=raw.vertProperties.data()+i;
            mesh.vertProperties.insert(mesh.vertProperties.end(),p,p+6);
            mesh.vertProperties.insert(mesh.vertProperties.end(),{0.f,0.f,input.vertices[8]});
        }
        return output(mesh,result);
    } catch (...) { return 1; }
}
