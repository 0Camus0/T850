#pragma once
#include <stb_truetype.h>
#include <string>
#include <video/BaseDriver.h>
#include <scene/PrimitiveManager.h>
#include <scene/PrimitiveInstance.h>
#include <scene/Quad.h>
namespace t850 {
  class TextRenderer {
  public:
    static constexpr int kMaxBatchChars = 256;

    stbtt_fontinfo font;

    stbtt_bakedchar cdata[96]; // ASCII 32..126 is 95 glyphsl
    Texture* ftex = nullptr;
    void LoadFromFile(float fontSize, std::string path, float textureSize = 512);
    // Rebake the font atlas at a new pixel size without recompiling shaders.
    void Rebake(float newFontSize);
    void Draw(float x, float y, const XVECTOR3& color, std::string);
    // Pixel-space draw: x,y in screen pixels (top-left origin).
    // Returns the X advance in pixels (width of rendered text).
    float DrawPixel(float px, float py, int screenW, int screenH,
                    const XVECTOR3& color, const std::string& text);
    // Pixel-space draw with uniform or non-uniform scale.
    // (px,py) is the top-left of the text area.  scale is applied to glyph quads.
    float DrawPixelScaled(float px, float py, float scaleX, float scaleY,
                          int screenW, int screenH,
                          const XVECTOR3& color, const std::string& text);
    // Measure text width in screen pixels without drawing.
    float MeasurePixel(const std::string& text, int screenW, int screenH);
    void Destroy();

    // Begin/End batched text drawing — sets state once, draws all text between.
    void BeginBatch();
    void EndBatch();

    // Batched version: collects all chars into one VB, one draw call per string.
    // Must be called between BeginBatch/EndBatch.
    float DrawPixelScaledBatched(float px, float py, float scaleX, float scaleY,
                                  int screenW, int screenH,
                                  const XVECTOR3& color, const std::string& text);

    // nullptr / 0 until LoadFromFile() succeeds, so Destroy() is safe when
    // CreateAssets() returned early and LoadFromFile() never ran (or failed
    // part-way through, before the quad/shader/constant buffer existed).
    int m_textureSize = 0;
    float m_fontSize = 0.0f;
    float m_ascent = 0.0f;       // ascent in baked-texture pixels (set by LoadFromFile)
    std::string m_fontPath;  // stored by LoadFromFile for Rebake
    ShaderBase* m_shader = nullptr;  // owned by the driver shader cache; Destroy() only clears it
    ConstantBuffer* m_CB = nullptr;
    Quad m_quad;

    // Batched text rendering resources
    VertexBuffer* m_batchVB = nullptr;
    IndexBuffer*  m_batchIB = nullptr;
    Quad::Vertex  m_batchVerts[kMaxBatchChars * 4];
    bool          m_batchActive = false;
  };
}