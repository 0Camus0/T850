#include <pch.h>
#include <debug/RuntimeTelemetry.h>
/*********************************************************
* Copyright (C) 2017 Daniel Enriquez (camus_mm@hotmail.com)
* All Rights Reserved
*
* You may use, distribute and modify this code under the
* following terms:
* ** Do not claim that you wrote this software
* ** A mention would be appreciated but not needed
* ** I do not and will not provide support, this software is "as is"
* ** Enjoy, learn and share.
*********************************************************/

#include <scene/PrimitiveManager.h>

#include <scene/RenderMesh.h>
#include <scene/RenderSkinnedMesh.h>
#include <scene/MutableMesh.h>
#include <terrain/HeightmapTerrain.h>
#include <terrain/HeightmapMesh.h>
#include <terrain/TerrainPlacement.h>
#include <scene/RenderQuad.h>
#include <scene/SplineWireframe.h>
#include <core/EngineContext.h>
#include <utils/Log.h>
#include <exception>

namespace t850 {
  namespace {
    // A primitive is not in PrimitiveManager::primitives until Create() returns. A
    // LoadingCancelled thrown out of Create()/CreateShader/CreateTexture/CreateRT must still
    // destroy the half-built object, so hold it here until the list takes ownership.
    template <typename T>
    struct PrimitiveDeleter {
      void operator()(T* primitive) const {
        if (!primitive) return;
        primitive->Destroy();
        delete primitive;
      }
    };
    template <typename T>
    using PrimitivePtr = std::unique_ptr<T, PrimitiveDeleter<T>>;
  }

  PrimitiveBase*	PrimitiveManager::GetPrimitive(unsigned int index) const {
    if (index >= primitives.size())
      return 0;

    return primitives[index];
  }

  int  PrimitiveManager::CreateTriangle() {
    return (int)(primitives.size() - 1);
  }

  int	 PrimitiveManager::CreateCube() {
    return (int)(primitives.size() - 1);
  }

  int	 PrimitiveManager::CreateMesh(const char *fname) {
    T8_UPLOAD_SOURCE(RuntimeTelemetry::UploadSource::AssetLoad);
    T8_CPU_WORK("gpu.upload_batch");
    // Probe: load to check if the model has skin/animation data. Owned by the guard so a
    // LoadingCancelled thrown out of Load/CreateShader/CreateTexture/CreateRT destroys it.
    PrimitivePtr<RenderMesh> probe(new RenderMesh());
    probe->SetEngineContext(m_engineContext);
    T8_LOG_INFO("Loading mesh begin: '%s'", fname);
    try {
      probe->Load(fname);
    } catch (const std::exception& ex) {
      T8_LOG_ERROR("Mesh '%s' threw while loading: %s", fname ? fname : "<null>", ex.what());
      return -1;
    }
    T8_LOG_INFO("Loading mesh: '%s'", fname);
    if (!probe->xFile) {
      T8_LOG_ERROR("Mesh '%s' failed to load; primitive creation aborted", fname);
      return -1;
    }

    // Check for skin data in any geometry
    bool hasSkin = false;
    if (probe->xFile && !probe->xFile->XMeshDataBase.empty() && probe->xFile->XMeshDataBase[0]) {
      xF::xMeshContainer* mc = probe->xFile->XMeshDataBase[0];
      for (auto& geom : mc->Geometry) {
        if ((geom.VertexAttributes & xF::xMeshGeometry::HAS_SKINWEIGHTS0) &&
            (geom.VertexAttributes & xF::xMeshGeometry::HAS_SKININDEXES0)) {
          hasSkin = true;
          break;
        }
      }
      // Also check for animation data without skin vertex attribs
      if (!hasSkin && mc->Animation.isAnimInfo && !mc->Animation.Animations.empty()) {
        hasSkin = true;
      }
    }

    PrimitiveBase* primitive = nullptr;
    if (hasSkin) {
      T8_LOG_INFO("Detected skinned/animated mesh, using RenderSkinnedMesh");
      PrimitivePtr<RenderSkinnedMesh> skinned(new RenderSkinnedMesh());
      skinned->SetEngineContext(m_engineContext);
      skinned->xFile = probe->xFile;
      skinned->m_asset = probe->m_asset;
      skinned->m_sourcePath = probe->m_sourcePath;
      probe->xFile = nullptr;  // transfer ownership
      probe->m_asset = nullptr;
      probe->m_sourcePath.clear();
      probe.reset();
      skinned->Create();
      primitive = skinned.release();
    } else {
      probe->Create();
      if (probe->Info.empty()) {
        T8_LOG_ERROR("Mesh '%s' has no drawable geometry; primitive creation aborted", fname);
        return -1;
      }
      primitive = probe.release();
    }

    // Keep ownership until push_back succeeds; if it throws, destroy the primitive.
    PrimitivePtr<PrimitiveBase> owned(primitive);
    primitives.push_back(primitive);
    (void)owned.release();
    T8_LOG_INFO("Mesh '%s' ready (primitive %d)", fname, (int)(primitives.size()-1));
    return (int)(primitives.size() - 1);
  }

  int PrimitiveManager::CreateSceneObject(const scene::SceneObjectDesc& object, std::string* error) {
    if (!object.heightmap) return CreateMesh(object.mesh.c_str());
    if (!object.mesh.empty()) {
      if (error) *error = "Scene object must select either mesh or heightmap, not both";
      return -1;
    }
    if (!object.heightmap->placements.empty() && !TerrainPlacementTransformSupported(object.rotation, object.scale)) {
      if (error) *error = "Placement terrain must have zero rotation and unit scale; set dimensions in the terrain descriptor";
      return -1;
    }
    PrimitivePtr<HeightmapMesh> mesh(new HeightmapMesh());
    mesh->SetEngineContext(m_engineContext);
    if (!mesh->ReplaceTerrain(*object.heightmap, error)) {
      mesh->Destroy();
      return -1;
    }
    primitives.push_back(mesh.get());
    mesh.release();
    return static_cast<int>(primitives.size() - 1);
  }

  int PrimitiveManager::CreateMutableMesh() {
    PrimitivePtr<MutableMesh> primitive(new MutableMesh());
    primitive->SetEngineContext(m_engineContext);
    primitive->Create();
    primitives.push_back(primitive.get());
    primitive.release();
    return static_cast<int>(primitives.size() - 1);
  }

  int PrimitiveManager::CreateQuad() {
    PrimitivePtr<RenderQuad> primitive(new RenderQuad());
    primitive->SetEngineContext(m_engineContext);
    primitive->Create();
    primitives.push_back(primitive.get());
    primitive.release();
    return (int)(primitives.size() - 1);
  }

  int PrimitiveManager::CreateSpline(Spline& spline)
  {
    PrimitivePtr<SplineWireframe> primitive(new SplineWireframe());
    primitive->SetEngineContext(m_engineContext);
    primitive->m_spline = &spline;
    primitive->Create();
    primitives.push_back(primitive.get());
    primitive.release();
    return (int)(primitives.size() - 1);
  }

  void PrimitiveManager::SetSceneProps(SceneProps *p) {
    for (unsigned int i = 0; i < primitives.size(); i++) {
      primitives[i]->SetSceneProps(p);
    }
  }

  void PrimitiveManager::SetEngineContext(EngineContext* context) {
    m_engineContext = context;
    for (PrimitiveBase* primitive : primitives) {
      if (primitive)
        primitive->SetEngineContext(context);
    }
  }

  void PrimitiveManager::Init()
  {
    if (!primitives.empty()) return; // already initialised
    primitives.resize(COUNT);
    PrimitivePtr<RenderQuad> quad(new RenderQuad());
    quad->SetEngineContext(m_engineContext);
    quad->Create();
    primitives[QUAD] = quad.release();
  }

  void PrimitiveManager::DrawPrimitives() {
    for (unsigned int i = 0; i < primitives.size(); i++) {
      primitives[i]->Draw(0, &(*pVP).m[0][0]);
    }
  }

  void PrimitiveManager::DestroyPrimitives() {
    for (unsigned int i = 0; i < primitives.size(); i++) {
      if (primitives[i]) {
        primitives[i]->Destroy();
        delete primitives[i];
      }
    }
    primitives.clear();
  }
}
