#pragma once
#include <video/BaseDriver.h>
namespace t850 {
  struct Quad {
    struct Vertex {
      float x, y,z,w, s, t;
    };
    void Init();
    void Destroy();
    void Set();

    // nullptr until Init() succeeds, so Destroy()/Set() are safe on a
    // never-created (or already-destroyed) quad.
    IndexBuffer*		m_IB = nullptr;
    VertexBuffer*		m_VB = nullptr;
    Vertex m_vertex[4];
    unsigned short	m_index[6];
  };


}