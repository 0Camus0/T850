#include <pch.h>
#include <debug/RuntimeTelemetry.h>
#include <scene/TextRenderer.h>
#include <scene/RenderQueue.h>
#include <utils/Log.h>
#include <utils/ResourceLocator.h>
#include <utils/Utils.h>
#define STB_TRUETYPE_IMPLEMENTATION
#include <stb_truetype.h>
#include <fstream>

#if defined(USING_GL_COMMON)
#include <video/gl/GLShader.h>
#include <video/gl/GLDriver.h>
#endif
#if defined(OS_WINDOWS)
#include <video/d3d11/D3D11Shader.h>
#include <video/d3d11/D3D11Driver.h>
#endif
namespace t850 {
  extern Device*            T8Device;
  extern DeviceContext*     T8DeviceContext;
  void TextRenderer::LoadFromFile(float fontSize, std::string path, float textureSize)
  {
    // Release any previous (partial or full) state first: a failed reload
    // must not leave stale buffers, and Destroy() is safe when nothing was
    // created yet.
    Destroy();
    m_fontSize = fontSize;
    m_textureSize = (int)textureSize;
    m_fontPath = path;
    std::vector<unsigned char> ttf_buffer;
    if (!ResourceLocator::Instance().ReadBinary(path, ttf_buffer)) {
      T8_LOG_ERROR("[TextRenderer] Failed to load font '%s'", path.c_str());
      return;
    }
    std::vector<unsigned char> temp_bitmap(static_cast<size_t>(m_textureSize) * static_cast<size_t>(m_textureSize));


    stbtt_BakeFontBitmap(ttf_buffer.data(), 0, fontSize, temp_bitmap.data(), m_textureSize, m_textureSize, 32, 96, cdata);

    // Compute ascent for DrawPixelScaled (must happen before ttf_buffer is freed)
    stbtt_InitFont(&font, ttf_buffer.data(), stbtt_GetFontOffsetForIndex(ttf_buffer.data(), 0));
    {
      int asc, desc, gap;
      stbtt_GetFontVMetrics(&font, &asc, &desc, &gap);
      float fScale = stbtt_ScaleForPixelHeight(&font, fontSize);
      m_ascent = asc * fScale;
    }

    if (g_pBaseDriver->NeedsVFlip()) { //OpenGL is loading the texture upside down T_T
	  size_t sx = (size_t)m_textureSize*m_textureSize;
      for (size_t i = 0; i < sx / 2; i++)
      {
        char temp = temp_bitmap[i];
        temp_bitmap[i] = temp_bitmap[sx - i - 1];
        temp_bitmap[sx - i - 1] = temp;
      }
      for (size_t i = 0; i < (size_t)m_textureSize; i++)
      {
        for (size_t j = 0; j < (size_t)m_textureSize / 2; j++)
        {
          char temp = temp_bitmap[j + i*m_textureSize];
          temp_bitmap[j + i*m_textureSize] = temp_bitmap[m_textureSize - j - 1 + m_textureSize*i];
          temp_bitmap[m_textureSize - j - 1 + m_textureSize*i] = temp;
        }
      }
    }

    if (!T8Device) {
      T8_LOG_ERROR("[TextRenderer] T8Device is null; skipping font atlas and buffers");
      return; // m_quad/m_CB/m_batch* stay null (Destroy() is safe); callers check ftex
    }
    ftex = T8Device->CreateTextureFromMemory(temp_bitmap.data(), m_textureSize, m_textureSize, 1, path);
    if (ftex) {
      ftex->params = TextBasicParams::CLAMP_TO_EDGE;
      ftex->SetTextureParams();
    }
    //Create Quad
    m_quad.Init();
    /*SHADERS*/
    char *vsSourceP = nullptr;
    char *fsSourceP = nullptr;
    const char* vsName = nullptr;
    const char* fsName = nullptr;
    if (g_pBaseDriver->UsesGLSL()) {
      vsName = "Shaders/VS_Text.glsl";
      fsName = "Shaders/FS_Text.glsl";
    }
    else {
      vsName = "Shaders/VS_Text.hlsl";
      fsName = "Shaders/FS_Text.hlsl";
    }
    vsSourceP = file2string(vsName);
    fsSourceP = file2string(fsName);

    if (!vsSourceP || !fsSourceP) {
      T8_LOG_ERROR("[TextRenderer] LoadFromFile skipped: failed loading shader source(s) %s, %s", vsName, fsName);
      free(vsSourceP);
      free(fsSourceP);
      return;
    }
    std::string vstr = std::string(vsSourceP);
    std::string fstr = std::string(fsSourceP);

    if (g_pBaseDriver->UsesGLSL()) {
#if defined(USING_OPENGL)
	std::string Defines = "";
	Defines += "#version 130\n\n";
	Defines += "#define lowp \n\n";
	Defines += "#define mediump \n\n";
	Defines += "#define highp \n\n";
	vstr = Defines + vstr;
	fstr = Defines + fstr;
#elif defined(USING_GL_COMMON)
	std::string Defines = "";
	Defines += "#version 300 es\n\n";
	Defines += "#define ES_30\n\n";
	vstr = Defines + vstr;
	fstr = Defines + fstr;
#endif
    }

    free(vsSourceP);
    free(fsSourceP);

    int shaderID = g_pBaseDriver->CreateShader(vstr, fstr, ShaderKey(), vsName, fsName);
    m_shader = g_pBaseDriver->GetShaderIdx(shaderID);


    t850::BufferDesc bdesc;
    bdesc.byteWidth = sizeof(XVECTOR3);
    bdesc.usage = BufferUsage::DEFAULT;
    m_CB = (t850::ConstantBuffer*)T8Device->CreateBuffer(BufferType::CONSTANT, bdesc);

    // Pre-allocate batch VB/IB for text batching
    {
      t850::BufferDesc vbDesc;
      vbDesc.byteWidth = sizeof(Quad::Vertex) * kMaxBatchChars * 4;
      vbDesc.usage = BufferUsage::DEFAULT;
      m_batchVB = (t850::VertexBuffer*)T8Device->CreateBuffer(BufferType::VERTEX, vbDesc);

      // Build index buffer: 0,1,2, 0,2,3,  4,5,6, 4,6,7, ...
      unsigned short batchIndices[kMaxBatchChars * 6];
      for (int i = 0; i < kMaxBatchChars; i++) {
        unsigned short base = (unsigned short)(i * 4);
        batchIndices[i * 6 + 0] = base + 2;
        batchIndices[i * 6 + 1] = base + 1;
        batchIndices[i * 6 + 2] = base + 0;
        batchIndices[i * 6 + 3] = base + 3;
        batchIndices[i * 6 + 4] = base + 2;
        batchIndices[i * 6 + 5] = base + 0;
      }
      t850::BufferDesc ibDesc;
      ibDesc.byteWidth = sizeof(unsigned short) * kMaxBatchChars * 6;
      ibDesc.usage = BufferUsage::DEFAULT;
      m_batchIB = (t850::IndexBuffer*)T8Device->CreateBuffer(BufferType::INDEX, ibDesc, batchIndices);
    }

    /*DEALLOCATE MEMORY*/
  }
  void TextRenderer::Draw(float x, float y,const XVECTOR3& color, std::string text)
  {
    if (!m_shader || !m_CB || !ftex || !m_quad.m_VB || !m_quad.m_IB || !T8DeviceContext) return;
    T8_DRAW_WORK("render.overlay.text");
    g_pBaseDriver->SetBlendState(BaseDriver::BlendStates::ALPHA_BLEND);
    g_pBaseDriver->SetDepthStencilState(BaseDriver::DepthStencilStates::READ);
    x = (x + 1)*0.5f * m_textureSize;
    y = (y - 1)*0.5f * m_textureSize;
    //y = -m_textureSize - y;
    m_quad.Set();
    m_shader->Set(*T8DeviceContext);
    MeshDrawStateTracker::Get().OnShaderChanged(m_shader);
    m_CB->UpdateFromBuffer(*T8DeviceContext, &color.x);
    m_CB->Set(*T8DeviceContext);
    ftex->Set(*T8DeviceContext, 0, "tex0");
    //ftex->SetSampler(*T8DeviceContext);
    float tempDiv = 1.0f / (float)m_textureSize;
    char* pT = &text[0];
    while (*pT) {
      if (*pT >= 32 && *pT < 128) {
        stbtt_aligned_quad q;
        stbtt_GetBakedQuad(cdata, m_textureSize, m_textureSize, *pT - 32, &x, &y, &q, 1);
        float tempx0Mul = (q.x0*tempDiv) * 2 - 1;
        float tempx1Mul = (q.x1*tempDiv) * 2 - 1;
        float tempy1Mul = (-q.y0*tempDiv) * 2 - 1;
        float tempy0Mul = (-q.y1*tempDiv) * 2 - 1;

        m_quad.m_vertex[0].x = tempx0Mul ;
        m_quad.m_vertex[0].y = tempy1Mul;
        m_quad.m_vertex[0].s = q.s0 ;
        m_quad.m_vertex[0].t = q.t0 ;

        m_quad.m_vertex[1].x = tempx0Mul;
        m_quad.m_vertex[1].y = tempy0Mul;
        m_quad.m_vertex[1].s = q.s0 ;
        m_quad.m_vertex[1].t = q.t1 ;

        m_quad.m_vertex[2].x = tempx1Mul ;
        m_quad.m_vertex[2].y = tempy0Mul ;
        m_quad.m_vertex[2].s = q.s1;
        m_quad.m_vertex[2].t = q.t1 ;

        m_quad.m_vertex[3].x = tempx1Mul;
        m_quad.m_vertex[3].y = tempy1Mul ;
        m_quad.m_vertex[3].s = q.s1;
        m_quad.m_vertex[3].t = q.t0 ;

        m_quad.m_VB->UpdateFromBuffer(*T8DeviceContext, m_quad.m_vertex);


        T8DeviceContext->DrawIndexed(6, 0, 0);

      }
      pT++;
    }
    g_pBaseDriver->SetBlendState(BaseDriver::BlendStates::BLEND_DEFAULT);
    g_pBaseDriver->SetDepthStencilState(BaseDriver::DepthStencilStates::DEPTH_DEFAULT);
  }

  float TextRenderer::MeasurePixel(const std::string& text, int screenW, int screenH) {
    // ftex is only set after the glyph atlas has been baked, so this also
    // covers a LoadFromFile() that failed before baking.
    if (m_textureSize <= 0 || !ftex) return 0.0f;
    // Simulate stbtt_GetBakedQuad advances without drawing.
    // The advance is in texture-space pixels, convert to screen pixels.
    float texX = 0.0f;
    float texY = 0.0f;
    float ts = (float)m_textureSize;
    for (char c : text) {
      if (c >= 32 && c < 128) {
        stbtt_aligned_quad q;
        stbtt_GetBakedQuad(cdata, m_textureSize, m_textureSize, c - 32,
                           &texX, &texY, &q, 1);
      }
    }
    // texX is now the total advance in texture-space pixels.
    // Map: texX / textureSize = fraction of NDC [0..1] half-width
    // screenPx = texX * screenW / textureSize
    return texX * (float)screenW / ts;
  }

  float TextRenderer::DrawPixel(float px, float py, int screenW, int screenH,
                                const XVECTOR3& color, const std::string& text) {
    // Convert pixel coords (top-left origin) to NDC for the legacy path.
    // Draw() internally negates NDC-Y, so we pass the "inverted" value
    // so the final vertex positions end up correct.
    float ndcX = (px / (float)screenW) * 2.0f - 1.0f;
    float ndcY = (py / (float)screenH) * 2.0f - 1.0f;
    Draw(ndcX, ndcY, color, text);
    return MeasurePixel(text, screenW, screenH);
  }

  float TextRenderer::DrawPixelScaled(float px, float py, float scaleX, float scaleY,
                                       int screenW, int screenH,
                                       const XVECTOR3& color, const std::string& text) {
    if (!m_shader || !m_CB || !ftex || !m_quad.m_VB || !m_quad.m_IB || !T8DeviceContext || m_textureSize <= 0)
      return 0.0f;
    T8_DRAW_WORK("render.overlay.text");
    g_pBaseDriver->SetBlendState(BaseDriver::BlendStates::ALPHA_BLEND);
    g_pBaseDriver->SetDepthStencilState(BaseDriver::DepthStencilStates::READ);

    m_quad.Set();
    m_shader->Set(*T8DeviceContext);
    MeshDrawStateTracker::Get().OnShaderChanged(m_shader);
    m_CB->UpdateFromBuffer(*T8DeviceContext, &color.x);
    m_CB->Set(*T8DeviceContext);
    ftex->Set(*T8DeviceContext, 0, "tex0");

    float sw = (float)screenW;
    float sh = (float)screenH;
    float ts = (float)m_textureSize;

    // stbtt cursor – place baseline at m_ascent so py = top of text
    float curX = 0.0f;
    float curY = m_ascent;

    const char* pT = text.c_str();
    while (*pT) {
      if (*pT >= 32 && (unsigned char)*pT < 128) {
        stbtt_aligned_quad q;
        stbtt_GetBakedQuad(cdata, m_textureSize, m_textureSize, *pT - 32,
                           &curX, &curY, &q, 1);

        // Glyph corners: texture-pixels → screen-pixels (scaled) → offset by label pos
        float gx0 = px + q.x0 * (sw / ts) * scaleX;
        float gy0 = py + q.y0 * (sh / ts) * scaleY;
        float gx1 = px + q.x1 * (sw / ts) * scaleX;
        float gy1 = py + q.y1 * (sh / ts) * scaleY;

        // Screen-pixels → NDC  (Y-down pixel → Y-up NDC)
        float nx0 = (gx0 / sw) * 2.0f - 1.0f;
        float ny0 = 1.0f - (gy0 / sh) * 2.0f;  // top  (higher NDC)
        float nx1 = (gx1 / sw) * 2.0f - 1.0f;
        float ny1 = 1.0f - (gy1 / sh) * 2.0f;  // bottom

        m_quad.m_vertex[0] = {nx0, ny0, 0.0f, 1.0f, q.s0, q.t0};
        m_quad.m_vertex[1] = {nx0, ny1, 0.0f, 1.0f, q.s0, q.t1};
        m_quad.m_vertex[2] = {nx1, ny1, 0.0f, 1.0f, q.s1, q.t1};
        m_quad.m_vertex[3] = {nx1, ny0, 0.0f, 1.0f, q.s1, q.t0};

        m_quad.m_VB->UpdateFromBuffer(*T8DeviceContext, m_quad.m_vertex);
        T8DeviceContext->DrawIndexed(6, 0, 0);
      }
      pT++;
    }

    g_pBaseDriver->SetBlendState(BaseDriver::BlendStates::BLEND_DEFAULT);
    g_pBaseDriver->SetDepthStencilState(BaseDriver::DepthStencilStates::DEPTH_DEFAULT);

    return MeasurePixel(text, screenW, screenH) * scaleX;
  }

  void TextRenderer::BeginBatch() {
    if (!m_shader || !ftex || !m_batchVB || !m_batchIB || !T8DeviceContext) return;
    T8_LOG_TRACE("[TextRenderer] BeginBatch");
    m_batchActive = true;
    g_pBaseDriver->SetBlendState(BaseDriver::BlendStates::ALPHA_BLEND);
    g_pBaseDriver->SetDepthStencilState(BaseDriver::DepthStencilStates::NONE);

    unsigned int stride = sizeof(Quad::Vertex);
    unsigned int offset = 0;
    MeshDrawStateTracker::Get().BindIndexedGeometry(*T8DeviceContext,
                                                    m_batchVB,
                                                    stride,
                                                    offset,
                                                    m_batchIB,
                                                    IndexBufferFormat::R16,
                                                    Topology::TRIANLE_LIST);
    m_shader->Set(*T8DeviceContext);
    MeshDrawStateTracker::Get().OnShaderChanged(m_shader);
    ftex->Set(*T8DeviceContext, 0, "tex0");
  }

  void TextRenderer::EndBatch() {
    T8_LOG_TRACE("[TextRenderer] EndBatch");
    m_batchActive = false;
    g_pBaseDriver->SetBlendState(BaseDriver::BlendStates::BLEND_DEFAULT);
    g_pBaseDriver->SetDepthStencilState(BaseDriver::DepthStencilStates::DEPTH_DEFAULT);
  }

  float TextRenderer::DrawPixelScaledBatched(float px, float py, float scaleX, float scaleY,
                                              int screenW, int screenH,
                                              const XVECTOR3& color, const std::string& text) {
    if (!m_CB || !m_batchVB || !m_batchIB || !T8DeviceContext || m_textureSize <= 0)
      return 0.0f;
    // Update color CB (small — just 12 bytes)
    m_CB->UpdateFromBuffer(*T8DeviceContext, &color.x);
    m_CB->Set(*T8DeviceContext);

    float sw = (float)screenW;
    float sh = (float)screenH;
    float ts = (float)m_textureSize;

    float curX = 0.0f;
    float curY = m_ascent;

    int charCount = 0;
    const char* pT = text.c_str();
    while (*pT && charCount < kMaxBatchChars) {
      if (*pT >= 32 && (unsigned char)*pT < 128) {
        stbtt_aligned_quad q;
        stbtt_GetBakedQuad(cdata, m_textureSize, m_textureSize, *pT - 32,
                           &curX, &curY, &q, 1);

        float gx0 = px + q.x0 * (sw / ts) * scaleX;
        float gy0 = py + q.y0 * (sh / ts) * scaleY;
        float gx1 = px + q.x1 * (sw / ts) * scaleX;
        float gy1 = py + q.y1 * (sh / ts) * scaleY;

        float nx0 = (gx0 / sw) * 2.0f - 1.0f;
        float ny0 = 1.0f - (gy0 / sh) * 2.0f;
        float nx1 = (gx1 / sw) * 2.0f - 1.0f;
        float ny1 = 1.0f - (gy1 / sh) * 2.0f;

        int vi = charCount * 4;
        m_batchVerts[vi + 0] = {nx0, ny0, 0.0f, 1.0f, q.s0, q.t0};
        m_batchVerts[vi + 1] = {nx0, ny1, 0.0f, 1.0f, q.s0, q.t1};
        m_batchVerts[vi + 2] = {nx1, ny1, 0.0f, 1.0f, q.s1, q.t1};
        m_batchVerts[vi + 3] = {nx1, ny0, 0.0f, 1.0f, q.s1, q.t0};
        charCount++;
      }
      pT++;
    }

    if (charCount > 0) {
      // Upload only the used portion and draw
      m_batchVB->descriptor.byteWidth = sizeof(Quad::Vertex) * charCount * 4;
      m_batchVB->UpdateFromBuffer(*T8DeviceContext, m_batchVerts);
      m_batchVB->descriptor.byteWidth = sizeof(Quad::Vertex) * kMaxBatchChars * 4;
      T8DeviceContext->DrawIndexed(charCount * 6, 0, 0);
    }

    return MeasurePixel(text, screenW, screenH) * scaleX;
  }

  void TextRenderer::Rebake(float newFontSize) {
    if (std::abs(newFontSize - m_fontSize) < 0.5f) return;
    m_fontSize = newFontSize;

    std::vector<unsigned char> ttf_buffer;
    if (!ResourceLocator::Instance().ReadBinary(m_fontPath, ttf_buffer)) {
      T8_LOG_ERROR("[TextRenderer] Failed to rebake font '%s'", m_fontPath.c_str());
      return;
    }
    std::vector<unsigned char> temp_bitmap(static_cast<size_t>(m_textureSize) * static_cast<size_t>(m_textureSize));

    stbtt_BakeFontBitmap(ttf_buffer.data(), 0, newFontSize, temp_bitmap.data(),
                         m_textureSize, m_textureSize, 32, 96, cdata);

    stbtt_InitFont(&font, ttf_buffer.data(), stbtt_GetFontOffsetForIndex(ttf_buffer.data(), 0));
    {
      int asc, desc, gap;
      stbtt_GetFontVMetrics(&font, &asc, &desc, &gap);
      float fScale = stbtt_ScaleForPixelHeight(&font, newFontSize);
      m_ascent = asc * fScale;
    }

    if (g_pBaseDriver->NeedsVFlip()) {
      size_t sx = (size_t)m_textureSize * m_textureSize;
      for (size_t i = 0; i < sx / 2; i++) {
        char temp = temp_bitmap[i];
        temp_bitmap[i] = temp_bitmap[sx - i - 1];
        temp_bitmap[sx - i - 1] = temp;
      }
      for (size_t i = 0; i < (size_t)m_textureSize; i++) {
        for (size_t j = 0; j < (size_t)m_textureSize / 2; j++) {
          char temp = temp_bitmap[j + i * m_textureSize];
          temp_bitmap[j + i * m_textureSize] = temp_bitmap[m_textureSize - j - 1 + m_textureSize * i];
          temp_bitmap[m_textureSize - j - 1 + m_textureSize * i] = temp;
        }
      }
    }

    if (ftex) ftex->release();
    if (!T8Device) {
      ftex = nullptr;
      return;
    }
    ftex = T8Device->CreateTextureFromMemory(temp_bitmap.data(), m_textureSize, m_textureSize, 1, m_fontPath);
    printf("[TextRenderer] Rebaked font at size %.1f\n", newFontSize);
  }

  void TextRenderer::Destroy()
  {
    // Idempotent: safe when LoadFromFile() never ran, failed before the
    // quad/shader/CB existed, or Destroy() already ran. Every member is
    // nullptr-initialized in the header, so the checks below never read
    // indeterminate state (the old Scene 4 SIGSEGV at 0x0).
    m_batchActive = false;
    m_quad.Destroy();
    if (m_CB) { m_CB->release(); m_CB = nullptr; }
    if (m_batchVB) { m_batchVB->release(); m_batchVB = nullptr; }
    if (m_batchIB) { m_batchIB->release(); m_batchIB = nullptr; }
    if (ftex) { ftex->release(); ftex = nullptr; }
    // m_shader is a borrowed pointer into BaseDriver::m_shaders (see
    // GetShaderIdx); the driver owns it, so only clear the borrow.
    m_shader = nullptr;
  }
}
