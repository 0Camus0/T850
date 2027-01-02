#include <pch.h>
#include <debug/RuntimeTelemetry.h>
#include <unordered_set>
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
#include <video/BaseDriver.h>
#include <scene/RenderMesh.h>
#include <utils/cil.h>
#include <utils/Log.h>
#include <utils/ShaderPermutationDump.h>
#include <utils/ResourceLocator.h>
#include <utils/RuntimeProfile.h>
#include <debug/RenderTrace.h>
#include <debug/LoadingProgress.h>
#include <core/Config.h>
#include <algorithm>
#include <ctime>
#include <iostream>
#include <string>
#include <fstream>
#include <string.h>
#include <chrono>
#include <filesystem>
#include <iomanip>
#include <sstream>
#include <atomic>
#include <cctype>
#include <cstdint>

#ifndef T850_DUMP_TEXTURE_UPLOADS
#define T850_DUMP_TEXTURE_UPLOADS 0
#endif

namespace t850 {
  namespace {
    uint64_t HashShaderStage(const std::string& source, const std::string& name) {
      constexpr uint64_t offsetBasis = 14695981039346656037ull;
      constexpr uint64_t prime = 1099511628211ull;
      uint64_t hash = offsetBasis;
      const auto append = [&](const std::string& value) {
        for (const unsigned char byte : value) {
          hash ^= byte;
          hash *= prime;
        }
        hash ^= 0xff;
        hash *= prime;
      };
      append(name);
      append(source);
      return hash;
    }

    void AppendCacheKeyPart(std::string& out, const std::string& part) {
      out += std::to_string(part.size());
      out += ':';
      out += part;
      out += ';';
    }

    std::string BuildUnkeyedShaderCacheKey(const std::string& vertexSource,
                                           const std::string& fragmentSource,
                                           const std::string& vertexName,
                                           const std::string& fragmentName,
                                           uint64_t flow,
                                           uint32_t target) {
      // Length-prefixed exact serialization: two different sources, names,
      // flows or targets always produce different keys (no hash collisions).
      std::string key;
      key.reserve(vertexSource.size() + fragmentSource.size() + vertexName.size() + fragmentName.size() + 96);
      AppendCacheKeyPart(key, vertexSource);
      AppendCacheKeyPart(key, fragmentSource);
      AppendCacheKeyPart(key, vertexName);
      AppendCacheKeyPart(key, fragmentName);
      AppendCacheKeyPart(key, std::to_string(flow));
      AppendCacheKeyPart(key, std::to_string(target));
      return key;
    }

  }

  ShaderFamilyId BaseDriver::IdentifyShaderFamily(const std::string& vertexSource,
                                                   const std::string& fragmentSource,
                                                   const std::string& vertexName,
                                                   const std::string& fragmentName) {
    return {HashShaderStage(vertexSource, vertexName),
            HashShaderStage(fragmentSource, fragmentName)};
  }

  bool ComputePipeline::SetValidatedLayout(const ComputePipelineDesc& desc,
      const std::vector<ComputeBindingLayoutDesc>& reflected, bool portableIndices) {
    if (desc.bindings.size() != reflected.size()) return false;
    std::unordered_set<uint32_t> indices;
    std::unordered_set<uint64_t> registers;
    auto validated = desc.bindings;
    for (auto& declared : validated) {
      const uint32_t nameSpace = declared.type == ComputeBindingType::Constants32 ? 0 :
        declared.type == ComputeBindingType::Sampler ? 1 :
        (declared.type == ComputeBindingType::ReadOnlyBuffer || declared.type == ComputeBindingType::ReadOnlyTexture) ? 2 : 3;
      if (!indices.insert(declared.bindingIndex).second ||
          !registers.insert((uint64_t(nameSpace) << 32) | declared.shaderRegister).second) return false;
      const ComputeBindingLayoutDesc* match = nullptr;
      for (const auto& resource : reflected) {
        if (resource.type == declared.type && (portableIndices ? resource.bindingIndex == declared.bindingIndex :
            resource.shaderRegister == declared.shaderRegister)) {
          if (match) return false;
          match = &resource;
        }
      }
      if (!match) {
        T8_LOG_ERROR("[Compute] '%s' no reflected binding for type=%d reg=%u idx=%u",
                     desc.debugName.c_str(), (int)declared.type, declared.shaderRegister, declared.bindingIndex);
        return false;
      }
      if (match->constantCount != declared.constantCount) {
        T8_LOG_ERROR("[Compute] '%s' type=%d reg=%u constantCount declared=%u reflected=%u",
                     desc.debugName.c_str(), (int)declared.type, declared.shaderRegister,
                     declared.constantCount, match->constantCount);
        return false;
      }
      if (match->dimension != declared.dimension) return false;
      if (match->storageFormat != ComputeStorageFormat::Unspecified) {
        if (declared.storageFormat != ComputeStorageFormat::Unspecified && declared.storageFormat != match->storageFormat)
          return false;
        declared.storageFormat = match->storageFormat;
      }
      if (declared.type == ComputeBindingType::ReadWriteTexture &&
          declared.storageFormat == ComputeStorageFormat::Unspecified) return false;
    }
    bindingLayout = std::move(validated);
    return true;
  }

  namespace {
    constexpr std::size_t kInlineComputeBindings = 32;

    // Same rules as the generic path below for at most 32 bindings: a consumed-bit mask
    // and fixed stacks instead of three unordered_sets per dispatch.
    bool ValidateBindingsInline(const std::vector<ComputeBindingDesc>& bindings,
                                const std::vector<ComputeBindingLayoutDesc>& bindingLayout) {
      uint32_t consumed = 0;
      const void* reads[kInlineComputeBindings];
      const void* writes[kInlineComputeBindings];
      std::size_t readCount = 0;
      std::size_t writeCount = 0;
      const auto addWrite = [&](const void* resource) {
        for (std::size_t i = 0; i < writeCount; ++i)
          if (writes[i] == resource) return false;
        writes[writeCount++] = resource;
        return true;
      };
      for (const auto& binding : bindings) {
        const ComputeBindingLayoutDesc* layout = nullptr;
        std::size_t layoutIndex = 0;
        for (std::size_t candidate = 0; candidate < bindingLayout.size(); ++candidate) {
          if (bindingLayout[candidate].type == binding.type &&
              bindingLayout[candidate].shaderRegister == binding.shaderRegister) {
            layout = &bindingLayout[candidate];
            layoutIndex = candidate;
          }
        }
        if (!layout || (consumed & (uint32_t(1) << layoutIndex)) != 0) return false;
        consumed |= uint32_t(1) << layoutIndex;
        if (binding.type == ComputeBindingType::Constants32) {
          if (!binding.constants || !binding.constantCount || binding.constantCount != layout->constantCount) return false;
        } else if (binding.type == ComputeBindingType::ReadOnlyBuffer && !binding.buffer) {
          if (!binding.inlineData || !binding.inlineBytes || !binding.inlineStride ||
              binding.inlineBytes % binding.inlineStride) return false;
        } else if (binding.type == ComputeBindingType::ReadOnlyBuffer || binding.type == ComputeBindingType::ReadWriteBuffer) {
          if (!binding.buffer || (binding.type == ComputeBindingType::ReadWriteBuffer &&
              binding.buffer->descriptor.access != ComputeBufferAccess::ReadWrite)) return false;
          if (binding.type == ComputeBindingType::ReadWriteBuffer) {
            if (!addWrite(binding.buffer)) return false;
          } else {
            reads[readCount++] = binding.buffer;
          }
        } else {
          const bool volume = layout->dimension == ComputeTextureDimension::Tex3D;
          const void* resource = volume
            ? static_cast<const void*>(binding.texture3D)
            : static_cast<const void*>(binding.texture);
          if (!resource) return false;
          if (binding.type == ComputeBindingType::ReadWriteTexture) {
            if (!addWrite(resource)) return false;
          } else if (binding.type == ComputeBindingType::ReadOnlyTexture) {
            reads[readCount++] = resource;
          } else {
            bool paired = false;
            for (const auto& sampled : bindings)
              if (sampled.type == ComputeBindingType::ReadOnlyTexture &&
                  sampled.shaderRegister == binding.shaderRegister &&
                  (volume ? sampled.texture3D == binding.texture3D : sampled.texture == binding.texture))
                paired = true;
            if (!paired) return false;
          }
        }
      }
      for (std::size_t w = 0; w < writeCount; ++w)
        for (std::size_t r = 0; r < readCount; ++r)
          if (writes[w] == reads[r]) return false;
      return true;
    }
  } // namespace

  bool ComputePipeline::ValidateBindings(const std::vector<ComputeBindingDesc>& bindings) const {
    if (bindings.size() != bindingLayout.size()) return false;
    if (bindings.size() <= kInlineComputeBindings)
      return ValidateBindingsInline(bindings, bindingLayout);
    std::unordered_set<const ComputeBindingLayoutDesc*> consumed;
    std::unordered_set<const void*> reads, writes;
    for (const auto& binding : bindings) {
      const ComputeBindingLayoutDesc* layout = nullptr;
      for (const auto& candidate : bindingLayout)
        if (candidate.type == binding.type && candidate.shaderRegister == binding.shaderRegister) layout = &candidate;
      if (!layout || !consumed.insert(layout).second) return false;
      if (binding.type == ComputeBindingType::Constants32) {
        if (!binding.constants || !binding.constantCount || binding.constantCount != layout->constantCount) return false;
      } else if (binding.type == ComputeBindingType::ReadOnlyBuffer && !binding.buffer) {
        if (!binding.inlineData || !binding.inlineBytes || !binding.inlineStride ||
            binding.inlineBytes % binding.inlineStride) return false;
      } else if (binding.type == ComputeBindingType::ReadOnlyBuffer || binding.type == ComputeBindingType::ReadWriteBuffer) {
        if (!binding.buffer || (binding.type == ComputeBindingType::ReadWriteBuffer &&
            binding.buffer->descriptor.access != ComputeBufferAccess::ReadWrite)) return false;
        if (binding.type == ComputeBindingType::ReadWriteBuffer) {
          if (!writes.insert(binding.buffer).second) return false;
        } else reads.insert(binding.buffer);
      } else {
        const bool volume = layout->dimension == ComputeTextureDimension::Tex3D;
        const void* resource = volume
          ? static_cast<const void*>(binding.texture3D)
          : static_cast<const void*>(binding.texture);
        if (!resource) return false;
        if (binding.type == ComputeBindingType::ReadWriteTexture) {
          if (!writes.insert(resource).second) return false;
        } else if (binding.type == ComputeBindingType::ReadOnlyTexture) reads.insert(resource);
        else {
          bool paired = false;
          for (const auto& sampled : bindings)
            if (sampled.type == ComputeBindingType::ReadOnlyTexture && sampled.shaderRegister == binding.shaderRegister &&
                (volume ? sampled.texture3D == binding.texture3D : sampled.texture == binding.texture)) paired = true;
          if (!paired) return false;
        }
      }
    }
    for (const void* resource : writes) if (reads.count(resource)) return false;
    return true;
  }

  BaseDriver*	g_pBaseDriver = 0;
  Device*           T8Device;	// Device for create resources
  DeviceContext*    T8DeviceContext; // Context to set and manipulate the resources

#include <utils/Checker.h>

  namespace {
    bool BaseDriverHasDevice(const char* operation) {
      if (T8Device)
        return true;
      T8_LOG_ERROR("[BaseDriver] %s: graphics device is null (driver initialization failed or driver was destroyed)",
                   operation);
      return false;
    }
  }

#if T850_DUMP_TEXTURE_UPLOADS
  namespace {
    constexpr uint32_t DDS_MAGIC = 0x20534444u;
    constexpr uint32_t DDSD_CAPS = 0x00000001u;
    constexpr uint32_t DDSD_HEIGHT = 0x00000002u;
    constexpr uint32_t DDSD_WIDTH = 0x00000004u;
    constexpr uint32_t DDSD_PITCH = 0x00000008u;
    constexpr uint32_t DDSD_PIXELFORMAT = 0x00001000u;
    constexpr uint32_t DDSD_MIPMAPCOUNT = 0x00020000u;
    constexpr uint32_t DDSD_LINEARSIZE = 0x00080000u;
    constexpr uint32_t DDPF_ALPHAPIXELS = 0x00000001u;
    constexpr uint32_t DDPF_FOURCC = 0x00000004u;
    constexpr uint32_t DDPF_RGB = 0x00000040u;
    constexpr uint32_t DDPF_LUMINANCE = 0x00020000u;
    constexpr uint32_t DDSCAPS_COMPLEX = 0x00000008u;
    constexpr uint32_t DDSCAPS_TEXTURE = 0x00001000u;
    constexpr uint32_t DDSCAPS_MIPMAP = 0x00400000u;
    constexpr uint32_t DDSCAPS2_CUBEMAP = 0x00000200u;
    constexpr uint32_t DDSCAPS2_CUBEMAP_POSITIVEX = 0x00000400u;
    constexpr uint32_t DDSCAPS2_CUBEMAP_NEGATIVEX = 0x00000800u;
    constexpr uint32_t DDSCAPS2_CUBEMAP_POSITIVEY = 0x00001000u;
    constexpr uint32_t DDSCAPS2_CUBEMAP_NEGATIVEY = 0x00002000u;
    constexpr uint32_t DDSCAPS2_CUBEMAP_POSITIVEZ = 0x00004000u;
    constexpr uint32_t DDSCAPS2_CUBEMAP_NEGATIVEZ = 0x00008000u;
    constexpr uint32_t DDS_RESOURCE_DIMENSION_TEXTURE2D = 3u;
    constexpr uint32_t DXGI_FORMAT_R16G16B16A16_FLOAT = 10u;

    std::atomic_uint g_textureUploadDumpCounter{0};

    uint32_t FourCC(char a, char b, char c, char d) {
      return static_cast<uint32_t>(static_cast<unsigned char>(a)) |
             (static_cast<uint32_t>(static_cast<unsigned char>(b)) << 8) |
             (static_cast<uint32_t>(static_cast<unsigned char>(c)) << 16) |
             (static_cast<uint32_t>(static_cast<unsigned char>(d)) << 24);
    }

    void WriteU32(std::ofstream& out, uint32_t value) {
      out.write(reinterpret_cast<const char*>(&value), sizeof(value));
    }

    std::string DumpSanitize(std::string value) {
      if (value.empty()) value = "texture";
      for (char& ch : value) {
        const unsigned char c = static_cast<unsigned char>(ch);
        if (!std::isalnum(c) && ch != '-' && ch != '_' && ch != '.') ch = '_';
      }
      constexpr std::size_t maxLen = 96;
      if (value.size() > maxLen) value = value.substr(value.size() - maxLen);
      return value;
    }

    uint32_t DumpMipCount(const Texture& tex) {
      return tex.mipmaps > 0 ? tex.mipmaps : 1;
    }

    uint32_t DumpFaceCount(const Texture& tex) {
      return (tex.cil_props & CIL_CUBE_MAP) ? 6u : 1u;
    }

    uint32_t DumpBytesPerPixel(const Texture& tex) {
      if (tex.cil_props & CIL_HALF_FLOAT) return 8u;
      if (tex.props & TextBasicFormat::CH_ALPHA) return 1u;
      if (tex.props & TextBasicFormat::CH_RGB) return 3u;
      return 4u;
    }

    uint32_t DumpCompressedBlockSize(const Texture& tex) {
      return (tex.cil_props & CIL_DXT3) || (tex.cil_props & CIL_DXT5) ? 16u : 8u;
    }

    uint32_t DumpCompressedFourCC(const Texture& tex) {
      if (tex.cil_props & CIL_DXT3) return FourCC('D', 'X', 'T', '3');
      if (tex.cil_props & CIL_DXT5) return FourCC('D', 'X', 'T', '5');
      return FourCC('D', 'X', 'T', '1');
    }

    std::size_t DumpComputedPayloadSize(const Texture& tex, bool compressed) {
      const uint32_t faces = DumpFaceCount(tex);
      const uint32_t mips = DumpMipCount(tex);
      std::size_t bytes = 0;
      for (uint32_t face = 0; face < faces; ++face) {
        uint32_t width = std::max(1u, tex.x);
        uint32_t height = std::max(1u, tex.y);
        for (uint32_t mip = 0; mip < mips; ++mip) {
          if (compressed) {
            const uint32_t blockSize = DumpCompressedBlockSize(tex);
            const uint32_t blocksX = std::max(1u, (width + 3u) / 4u);
            const uint32_t blocksY = std::max(1u, (height + 3u) / 4u);
            bytes += static_cast<std::size_t>(blocksX) * blocksY * blockSize;
          } else {
            bytes += static_cast<std::size_t>(width) * height * DumpBytesPerPixel(tex);
          }
          width = std::max(1u, width >> 1);
          height = std::max(1u, height >> 1);
        }
      }
      return bytes;
    }

    bool DumpWriteDDS(const std::filesystem::path& path, const Texture& tex, const unsigned char* data, std::size_t dataSize, bool compressed) {
      std::ofstream out(path, std::ios::binary);
      if (!out.is_open()) return false;

      const uint32_t width = std::max(1u, tex.x);
      const uint32_t height = std::max(1u, tex.y);
      const uint32_t mips = DumpMipCount(tex);
      const uint32_t faces = DumpFaceCount(tex);
      const bool cube = faces == 6;
      const bool dx10 = !compressed && (tex.cil_props & CIL_HALF_FLOAT);
      const uint32_t bpp = DumpBytesPerPixel(tex);
      const uint32_t pitchOrLinear = compressed
        ? std::max(1u, (width + 3u) / 4u) * DumpCompressedBlockSize(tex)
        : width * bpp;

      WriteU32(out, DDS_MAGIC);
      WriteU32(out, 124u);
      WriteU32(out, DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PIXELFORMAT |
                    (mips > 1 ? DDSD_MIPMAPCOUNT : 0u) |
                    (compressed ? DDSD_LINEARSIZE : DDSD_PITCH));
      WriteU32(out, height);
      WriteU32(out, width);
      WriteU32(out, pitchOrLinear);
      WriteU32(out, 0u);
      WriteU32(out, mips);
      for (int i = 0; i < 11; ++i) WriteU32(out, 0u);

      WriteU32(out, 32u);
      if (compressed || dx10) {
        WriteU32(out, DDPF_FOURCC);
        WriteU32(out, dx10 ? FourCC('D', 'X', '1', '0') : DumpCompressedFourCC(tex));
        WriteU32(out, 0u); WriteU32(out, 0u); WriteU32(out, 0u); WriteU32(out, 0u); WriteU32(out, 0u);
      } else if (tex.props & TextBasicFormat::CH_ALPHA) {
        WriteU32(out, DDPF_LUMINANCE);
        WriteU32(out, 0u);
        WriteU32(out, 8u);
        WriteU32(out, 0x000000ffu);
        WriteU32(out, 0u);
        WriteU32(out, 0u);
        WriteU32(out, 0u);
      } else if (tex.props & TextBasicFormat::CH_RGB) {
        WriteU32(out, DDPF_RGB);
        WriteU32(out, 0u);
        WriteU32(out, 24u);
        WriteU32(out, 0x000000ffu);
        WriteU32(out, 0x0000ff00u);
        WriteU32(out, 0x00ff0000u);
        WriteU32(out, 0u);
      } else {
        WriteU32(out, DDPF_RGB | DDPF_ALPHAPIXELS);
        WriteU32(out, 0u);
        WriteU32(out, 32u);
        WriteU32(out, 0x000000ffu);
        WriteU32(out, 0x0000ff00u);
        WriteU32(out, 0x00ff0000u);
        WriteU32(out, 0xff000000u);
      }

      WriteU32(out, DDSCAPS_TEXTURE | (mips > 1 ? (DDSCAPS_COMPLEX | DDSCAPS_MIPMAP) : 0u) | (cube ? DDSCAPS_COMPLEX : 0u));
      WriteU32(out, cube ? (DDSCAPS2_CUBEMAP | DDSCAPS2_CUBEMAP_POSITIVEX | DDSCAPS2_CUBEMAP_NEGATIVEX |
                            DDSCAPS2_CUBEMAP_POSITIVEY | DDSCAPS2_CUBEMAP_NEGATIVEY |
                            DDSCAPS2_CUBEMAP_POSITIVEZ | DDSCAPS2_CUBEMAP_NEGATIVEZ) : 0u);
      WriteU32(out, 0u);
      WriteU32(out, 0u);
      WriteU32(out, 0u);

      if (dx10) {
        WriteU32(out, DXGI_FORMAT_R16G16B16A16_FLOAT);
        WriteU32(out, DDS_RESOURCE_DIMENSION_TEXTURE2D);
        WriteU32(out, 0u);
        WriteU32(out, faces);
        WriteU32(out, 0u);
      }

      out.write(reinterpret_cast<const char*>(data), static_cast<std::streamsize>(dataSize));
      return out.good();
    }

    void DumpTextureUpload(const Texture& tex, const unsigned char* data, bool compressed, const char* source) {
      if (!data || tex.x == 0 || tex.y == 0) return;

      std::size_t payloadSize = tex.size > 0 ? tex.size : DumpComputedPayloadSize(tex, compressed);
      if (payloadSize == 0) return;

      std::filesystem::path dir = "texture_upload_dumps";
      std::error_code ec;
      std::filesystem::create_directories(dir, ec);
      if (ec) {
        T8_LOG_ERROR("[TextureDump] Failed to create '%s': %s", dir.string().c_str(), ec.message().c_str());
        return;
      }

      std::string label = !tex.filepath.empty() ? tex.filepath : tex.optname;
      if (label.empty()) label = source ? source : "texture";
      const unsigned index = g_textureUploadDumpCounter.fetch_add(1, std::memory_order_relaxed);
      std::ostringstream stem;
      stem << std::setw(5) << std::setfill('0') << index << "_"
           << DumpSanitize(label) << "_" << tex.x << "x" << tex.y
           << "_ch" << tex.m_channels << "_m" << DumpMipCount(tex)
           << ((tex.cil_props & CIL_CUBE_MAP) ? "_cube" : "")
           << (compressed ? "_compressed" : "");

      const std::filesystem::path ddsPath = dir / (stem.str() + ".dds");
      const std::filesystem::path metaPath = dir / (stem.str() + ".txt");
      if (DumpWriteDDS(ddsPath, tex, data, payloadSize, compressed)) {
        std::ofstream meta(metaPath);
        if (meta.is_open()) {
          meta << "source=" << (source ? source : "") << "\n";
          meta << "label=" << label << "\n";
          meta << "width=" << tex.x << "\n";
          meta << "height=" << tex.y << "\n";
          meta << "channels=" << tex.m_channels << "\n";
          meta << "mipmaps=" << DumpMipCount(tex) << "\n";
          meta << "payload_bytes=" << payloadSize << "\n";
          meta << "props=0x" << std::hex << tex.props << "\n";
          meta << "params=0x" << std::hex << tex.params << "\n";
          meta << "cil_props=0x" << std::hex << tex.cil_props << "\n";
        }
        T8_LOG_INFO("[TextureDump] Wrote %s", ddsPath.string().c_str());
      } else {
        T8_LOG_ERROR("[TextureDump] Failed to write %s", ddsPath.string().c_str());
      }
    }
  }
#endif

  bool		Texture::LoadTexture(const char *fn) {
    bool found = false;
    std::string path = "Textures/";
    filepath = path + std::string(fn);
    found = ResourceLocator::Instance().Exists(filepath);

    int x = 0, y = 0;
    unsigned char *buffer = 0;

    if (!found) {
      buffer = (unsigned char*)g_chkr.pixel_data;
      x = g_chkr.width;
      y = g_chkr.height;
      m_channels = g_chkr.bytes_per_pixel;
      T8_LOG_ERROR("Texture '%s' not found, loading checker", filepath.c_str());
    }
    else {
      //buffer = stbi_load(filepath.c_str(), &x, &y, &channels, 0);
      cil_props = 0;
      buffer = cil_load((filepath.c_str()), &x, &y, &mipmaps, &cil_props, &size);
    }

    if (!buffer) {
      T8_LOG_ERROR("Texture '%s' failed to load (unsupported or corrupt image)", filepath.c_str());
      return false;
    }

    bounded = 1;
    this->x = x;
    this->y = y;
    props = 0;

    if (cil_props&CIL_RGBA) {
      props |= TextBasicFormat::CH_RGBA;
      m_channels = 4;
    }
    else {
      props |= TextBasicFormat::CH_RGB;
      m_channels = 3;
    }

    memcpy(&optname[0], fn, strlen(fn));
    optname[strlen(fn)] = '\0';

  #if T850_DUMP_TEXTURE_UPLOADS
    DumpTextureUpload(*this, buffer, (cil_props & CIL_COMPRESSED) != 0, "LoadTexture");
  #endif

    if (cil_props & CIL_COMPRESSED) {
      T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
      T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, size, 0);
      LoadAPITextureCompressed(buffer);
    } else {
      T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
      T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture,
        size ? size : static_cast<uint64_t>(this->x) * this->y * m_channels, 0);
      LoadAPITexture(T8DeviceContext, buffer);
    }
    if (found) {
      cil_free_buffer(buffer, cil_props);
    }

    return true;
  }

  bool Texture::LoadFromMemory(const unsigned char * buff, int w, int h, int channels, const char* debugName)
  {
    T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
    T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture,
      buff && w > 0 && h > 0 ? static_cast<uint64_t>(w) * h * channels : 0, 0);
    m_channels = channels;
    cil_props = 0;

    if (!buff)
      return false;

    bounded = 1;
    this->x = w;
    this->y = h;
    props = 0;

    if (channels == 4) {
      props |= TextBasicFormat::CH_RGBA;
    }
    else if (channels == 3){
      props |= TextBasicFormat::CH_RGB;
    }
    else if (channels == 1) {
      props |= TextBasicFormat::CH_ALPHA;
    }

    if (debugName && debugName[0]) {
      std::strncpy(optname, debugName, sizeof(optname) - 1);
      optname[sizeof(optname) - 1] = '\0';
    }

#if T850_DUMP_TEXTURE_UPLOADS
    DumpTextureUpload(*this, buff, false, "LoadFromMemory");
#endif

    LoadAPITexture(T8DeviceContext, const_cast<unsigned char*>(buff));

    return true;
  }

  bool Texture::CreateCubeMap(const unsigned char * buff, int w, int h)
  {
    T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
    T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture,
      buff && w > 0 && h > 0 ? static_cast<uint64_t>(w) * h * 24 : 0, 0);
    m_channels = 4;
    cil_props = CIL_CUBE_MAP;
    bounded = 1;
    this->x = w;
    this->y = h;
    props = 0;

    if (m_channels == 4) {
      props |= TextBasicFormat::CH_RGBA;
    }
    else if (m_channels == 3) {
      props |= TextBasicFormat::CH_RGB;
    }
    else if (m_channels == 1) {
      props |= TextBasicFormat::CH_ALPHA;
    }
#if T850_DUMP_TEXTURE_UPLOADS
    DumpTextureUpload(*this, buff, false, "CreateCubeMap");
#endif
    LoadAPITexture(T8DeviceContext, const_cast<unsigned char*>(buff));
    return true;
  }

  uint64_t Texture::UploadByteSize() const {
    if (cil_props & CIL_COMPRESSED) return size;
    const unsigned bytesPerPixel = cil_props & CIL_HALF_FLOAT ? 8u : (std::max)(1u, m_channels);
    return RuntimeTelemetry::TextureUploadBytes(x, y, mipmaps, cil_props & CIL_CUBE_MAP ? 6u : 1u, bytesPerPixel);
  }

  void Texture::release() {
    DestroyAPITexture();
    delete this;
  }

  bool BaseRT::IsColorFormat(int format) {
    return format == RGB8 || format == RGBA8 || format == RGBA16F ||
           format == RGBA32F || format == R8 || format == F16 || format == F32;
  }

  bool BaseRT::IsDepthFormat(int format) {
    return format == NOTHING || format == FD16 || format == F32 || format == CUBE_F32;
  }

  bool BaseRT::ValidateDescriptor(int count, int color, int depth, int width, int height,
                                 const std::vector<int>& formats, std::string& diagnostic) {
    diagnostic.clear();
    const auto invalid = [&](const std::string& feature) {
      diagnostic = "[InvalidRenderTarget] " + feature;
      return false;
    };
    if (count < 0 || count > 8) return invalid("color_count=" + std::to_string(count));
    if (!IsColorFormat(color) && color != NOTHING) return invalid("color_format=" + std::to_string(color));
    if (!IsDepthFormat(depth)) return invalid("depth_format=" + std::to_string(depth));
    if (width <= 0 || height <= 0) return invalid("extent must be positive");
    if (!formats.empty() && formats.size() != static_cast<size_t>(count))
      return invalid("color_formats count does not match color_count");
    for (const int format : formats) {
      if (!IsColorFormat(format)) return invalid("color_format=" + std::to_string(format));
    }
    if (count > 0 && formats.empty() && color == NOTHING) return invalid("color attachment has no format");
    if (count == 0 && depth == NOTHING) return invalid("no color or depth attachments");
    if (depth == CUBE_F32 && width != height) return invalid("cube extent must be square");
    return true;
  }

  bool BaseDriver::ValidateRenderTarget(int count, int color, int depth, int targetWidth, int targetHeight,
                                       bool generateMips, const std::vector<int>& formats,
                                       std::string& diagnostic) const {
    if (!BaseRT::ValidateDescriptor(count, color, depth, targetWidth, targetHeight, formats, diagnostic)) return false;
    const auto unsupported = [&](const std::string& feature) {
      diagnostic = "[UnsupportedRenderTarget] backend=" + std::string(ApiTag()) + " feature=" + feature;
      return false;
    };
    if (static_cast<unsigned>(count) > MaxRenderTargetColorAttachments()) return unsupported("color_count");
    if (depth == BaseRT::CUBE_F32 && !SupportsCubeRenderTargets()) return unsupported("cube render targets");
    if (!SupportsRenderTargetDepthFormat(depth)) return unsupported("depth_format=" + std::to_string(depth));
    if (formats.empty()) {
      if (count > 0 && !SupportsRenderTargetColorFormat(color)) return unsupported("color_format=" + std::to_string(color));
    } else {
      for (const int format : formats) {
        if (!SupportsRenderTargetColorFormat(format)) return unsupported("color_format=" + std::to_string(format));
      }
    }
    if (generateMips && !SupportsRenderTargetMipGeneration()) return unsupported("generate_mips");
    return true;
  }

  bool BaseDriver::ValidateShaderComparisonSamplers(bool required, const std::string& shader,
                                                   const char* stage, uint64_t keyBits,
                                                   std::string& diagnostic) const {
    diagnostic.clear();
    if (!required || SupportsComparisonSamplers()) return true;
    diagnostic = "[UnsupportedShaderFeature] backend=" + std::string(ApiTag()) +
      " shader=" + shader + " stage=" + stage + " key=" + std::to_string(keyBits) +
      " feature=comparison_sampler";
    return false;
  }

  bool BaseRT::LoadRT(int nrt, int cf, int df, int w, int h, bool GenMips) {
    std::string diagnostic;
    if (!ValidateDescriptor(nrt, cf, df, w, h, {}, diagnostic)) {
      T8_LOG_ERROR("%s", diagnostic.c_str());
      return false;
    }
    this->number_RT = nrt;
    this->color_format = cf;
    this->depth_format = df;
    this->w = w;
    this->h = h;
    this->GenMips = GenMips;
    this->perColorFormats.clear();
    return LoadAPIRT();
  }

  bool BaseRT::LoadRT(int nrt, const std::vector<int>& perCF, int df, int w, int h, bool GenMips) {
    std::string diagnostic;
    if (!ValidateDescriptor(nrt, perCF.empty() ? RGBA8 : perCF[0], df, w, h, perCF, diagnostic)) {
      T8_LOG_ERROR("%s", diagnostic.c_str());
      return false;
    }
    this->number_RT = nrt;
    this->color_format = perCF.empty() ? RGBA8 : perCF[0]; // fallback
    this->depth_format = df;
    this->w = w;
    this->h = h;
    this->GenMips = GenMips;
    this->perColorFormats = perCF;
    return LoadAPIRT();
  }

  void BaseRT::release() {
    DestroyAPIRT();
    delete this;
  }

  bool ShaderBase::CreateShader(std::string src_vs, std::string src_fs, ShaderKey key, const std::string& vs_name, const std::string& fs_name) {
    std::string Defines;
    if (key.isValid()) {

#if defined(USING_OPENGL)
      if (g_pBaseDriver->UsesGLSL()) {
        Defines += "#version 330\n\n";
        Defines += "#define ES_30\n\n";
      }
#elif defined(USING_OPENGL_ES30) || defined(USING_OPENGL_ES31)
      if (g_pBaseDriver->UsesGLSL()) {
        Defines += "#version 300 es\n\n";
        Defines += "#define ES_30\n\n";
      }
#endif
#if VDEBUG_NO_LIGHT
      Defines += "#define NO_LIGHT\n\n";
#endif
#if VDEBUG_SIMPLE_COLOR
      Defines += "#define SIMPLE_COLOR\n\n";
#endif

      // Vertex attributes
      if (key.has(ShaderKey::HAS_NORMALS))    Defines += "#define USE_NORMALS\n\n";
      if (key.has(ShaderKey::HAS_TEXCOORD0))  Defines += "#define USE_TEXCOORD0\n\n";
      if (key.has(ShaderKey::HAS_TEXCOORD1))  Defines += "#define USE_TEXCOORD1\n\n";
      if (key.has(ShaderKey::HAS_TEXCOORD2))  Defines += "#define USE_TEXCOORD2\n\n";
      if (key.has(ShaderKey::HAS_TEXCOORD3))  Defines += "#define USE_TEXCOORD3\n\n";
      if (key.has(ShaderKey::HAS_TANGENTS))   Defines += "#define USE_TANGENTS\n\n";
      if (key.has(ShaderKey::HAS_BINORMALS))  Defines += "#define USE_BINORMALS\n\n";

      // Texture maps
      if (key.has(ShaderKey::DIFFUSE_MAP))    Defines += "#define DIFFUSE_MAP\n\n";
      if (key.has(ShaderKey::SPECULAR_MAP))   Defines += "#define SPECULAR_MAP\n\n";
      if (key.has(ShaderKey::GLOSS_MAP))      Defines += "#define GLOSS_MAP\n\n";
      if (key.has(ShaderKey::NORMAL_MAP))     Defines += "#define NORMAL_MAP\n\n";
      if (key.has(ShaderKey::REFLECT_MAP))    Defines += "#define REFLECT_MAP\n#define EMISSIVE_MAP\n\n";
      if (key.has(ShaderKey::HEIGHT_MAP))     Defines += "#define HEIGHT_MAP\n\n";
      if (key.has(ShaderKey::METALLIC_MAP))   Defines += "#define METALLIC_MAP\n\n";
      if (key.has(ShaderKey::CLEARCOAT_MAP))  Defines += "#define CLEARCOAT_MAP\n\n";
      if (key.has(ShaderKey::SHEEN_COLOR_MAP)) Defines += "#define SHEEN_COLOR_MAP\n\n";
      if (key.has(ShaderKey::SHEEN_ROUGHNESS_MAP)) Defines += "#define SHEEN_ROUGHNESS_MAP\n\n";
      if (key.has(ShaderKey::CLEARCOAT_ROUGHNESS_MAP)) Defines += "#define CLEARCOAT_ROUGHNESS_MAP\n\n";
      if (key.has(ShaderKey::OCCLUSION_MAP)) Defines += "#define OCCLUSION_MAP\n\n";
      if (key.has(ShaderKey::SPECULAR_FACTOR_MAP)) Defines += "#define SPECULAR_FACTOR_MAP\n\n";
      if (key.has(ShaderKey::SPECULAR_COLOR_MAP)) Defines += "#define SPECULAR_COLOR_MAP\n\n";
      if (key.has(ShaderKey::TRANSMISSION_MAP)) Defines += "#define TRANSMISSION_MAP\n\n";
      if (key.has(ShaderKey::LIGHTMAP_MAP)) Defines += "#define LIGHTMAP_MAP\n\n";

      // Material conventions
      if (key.has(ShaderKey::GLTF_TANGENT_SPACE)) Defines += "#define GLTF_TANGENT_SPACE\n\n";

      // Skinning
      if (key.has(ShaderKey::HAS_SKINNING))      Defines += "#define USE_SKINNING\n\n";
      if (key.has(ShaderKey::HAS_SKINNING_QT))   Defines += "#define USE_SKINNING_QT\n\n";
      if (key.has(ShaderKey::HAS_SKINNING_TEX))  Defines += "#define USE_SKINNING_TEXTURE\n\n";

      // Special modes
      if (key.has(ShaderKey::NO_LIGHT))       Defines += "#define NO_LIGHT\n\n";
      if (key.has(ShaderKey::OMNI_SHADOWS))   Defines += "#define OMNIDIRECTIONAL_SH\n\n";
      if (key.has(ShaderKey::NO_ENVIRONMENT)) Defines += "#define NO_ENVIRONMENT\n\n";
      if (key.has(ShaderKey::FLUID_SURFACE))  Defines += "#define FLUID_SURFACE\n\n";
      if (key.has(ShaderKey::NO_ALPHA_TEST))  Defines += "#define NO_ALPHA_TEST\n\n";

      // Effect toggles
      if (key.has(ShaderKey::PARALLAX))       Defines += "#define ENABLE_PARALLAX\n\n";
      if (key.has(ShaderKey::SHADOWS))        Defines += "#define ENABLE_SHADOWS\n\n";
      if (key.has(ShaderKey::SSAO))           Defines += "#define ENABLE_SSAO\n\n";
      if (key.has(ShaderKey::AUTO_FOCUS))     Defines += "#define AUTO_FOCUS\n\n";
      if (key.has(ShaderKey::GOD_RAYS))       Defines += "#define ENABLE_GOD_RAYS\n\n";

      // Pass type
      switch (key.getPass()) {
      case PassType::FORWARD:            Defines += "#define FORWARD_PASS\n\n"; break;
      case PassType::GBUFFER:            Defines += "#define G_BUFFER_PASS\n\n"; break;
      case PassType::SHADOW_MAP:         Defines += "#define SHADOW_MAP_PASS\n\n"; break;
      case PassType::FSQUAD_1_TEX:       Defines += "#define FSQUAD_1_TEX\n\n"; break;
      case PassType::FSQUAD_2_TEX:       Defines += "#define FSQUAD_2_TEX\n\n"; break;
      case PassType::FSQUAD_3_TEX:       Defines += "#define FSQUAD_3_TEX\n\n"; break;
      case PassType::DEFERRED:           Defines += "#define DEFERRED_PASS\n\n"; break;
      case PassType::SHADOW_COMP:        Defines += "#define SHADOW_COMP_PASS\n\n"; break;
      case PassType::VERTICAL_BLUR:      Defines += "#define VERTICAL_BLUR_PASS\n\n"; break;
      case PassType::HORIZONTAL_BLUR:    Defines += "#define HORIZONTAL_BLUR_PASS\n\n"; break;
      case PassType::ONE_PASS_BLUR:      Defines += "#define ONE_PASS_BLUR\n\n"; break;
      case PassType::BRIGHT:             Defines += "#define BRIGHT_PASS\n\n"; break;
      case PassType::HDR_COMP:           Defines += "#define HDR_COMP_PASS\n\n"; break;
      case PassType::ADAPT_LUMINANCE:    Defines += "#define ADAPT_LUMINANCE_PASS\n\n"; break;
      case PassType::COC:                Defines += "#define COC_PASS\n\n"; break;
      case PassType::COMBINE_COC:        Defines += "#define COMBINE_COC_PASS\n\n"; break;
      case PassType::DOF:                Defines += "#define DOF_PASS\n\n"; break;
      case PassType::DOF_2:              Defines += "#define DOF_PASS_2\n\n"; break;
      case PassType::BACKBUFFER:         Defines += "#define BACKBUFFER_PASS\n\n"; break;
      case PassType::GOD_RAY_CALCULATION: Defines += "#define GOD_RAY_CALCULATION_PASS\n\n"; break;
      case PassType::GOD_RAY_BLEND:      Defines += "#define GOD_RAY_BLEND_PASS\n\n"; break;
      case PassType::SSAO:               Defines += "#define SSAO_PASS\n\n"; break;
      case PassType::RAY_MARCH:          Defines += "#define RAY_MARCH\n\n"; break;
      case PassType::RADIAL_DEPTH:       Defines += "#define RADIAL_DEPTH_PASS\n\n"; break;
      case PassType::LIGHT_RAY_MARCHING: Defines += "#define LIGHT_RAY_MARCHING\n\n"; break;
      case PassType::LIGHT_ADD:          Defines += "#define LIGHT_ADD\n\n"; break;
      case PassType::PARTICLE_COMPOSITE: Defines += "#define PARTICLE_COMPOSITE\n\n"; break;
      case PassType::FADE:               Defines += "#define FADE\n\n"; break;
      case PassType::LENS_FLARE_SUN:     Defines += "#define LENS_FLARE_SUN\n\n"; break;
      case PassType::LENS_FLARE_GHOST:   Defines += "#define LENS_FLARE_GHOST\n\n"; break;
      case PassType::DEFERRED_LDR:       Defines += "#define DEFERRED_LDR_PASS\n\n"; break;
      case PassType::DEFERRED_LIGHT_VOLUME: Defines += "#define DEFERRED_LIGHT_VOLUME_PASS\n\n"; break;
      case PassType::CASCADE_DEBUG:      Defines += "#define CASCADE_DEBUG_PASS\n\n"; break;
      default: break;
      }

      src_vs = Defines + src_vs;
      src_fs = Defines + src_fs;
    }
    m_sourceDefines = Defines;
    this->key = key;
    if (!CreateShaderAPI(src_vs, src_fs, vs_name, fs_name)) {
      T8_LOG_ERROR("Shader defines for failed key 0x%016llX [VS='%s' FS='%s']:\n%s", static_cast<unsigned long long>(key.bits), vs_name.c_str(), fs_name.c_str(), Defines.c_str());
      return false;
    }
    ShaderPermutationDump::Record(key, vs_name, fs_name, Defines);
    return true;
  }
  void ShaderBase::release()
  {
    DestroyAPIShader();
    delete this;
  }
  Texture * BaseDriver::GetRTTexture(int id, int index)
  {
    if (id < 0 || id >= (int)RTs.size() || !RTs[id]) {
      T8_LOG_ERROR("[BaseDriver] GetRTTexture: invalid RT handle %d (count=%d)", id, (int)RTs.size());
      return nullptr;
    }

    if (index == DEPTH_ATTACHMENT) {
      return RTs[id]->pDepthTexture;
    }
    if (index < 0 || index >= (int)RTs[id]->vColorTextures.size()) {
      T8_LOG_ERROR("[BaseDriver] GetRTTexture: RT %d has no color attachment %d (count=%d)",
                   id, index, (int)RTs[id]->vColorTextures.size());
      return nullptr;
    }
    return RTs[id]->vColorTextures[index];
  }
  ShaderBase* BaseDriver::GetShader(ShaderKey key, ShaderFamilyId family)
  {
    const ShaderProgramKey programKey{family, key.bits, GetShaderProgramFlow(), GetShaderProgramTargetId()};
    return GetShader(programKey);
  }
  ShaderBase* BaseDriver::GetShader(const ShaderProgramKey& programKey)
  {
    if (ShaderBase* shader = m_shaderPrograms.Find(programKey))
      return shader;
    fprintf(stderr, "[ShaderProgramKey] GetShader miss: family 0x%016llX:0x%016llX key 0x%016llX (pass=%d) flow=%llu target=%u\n",
            static_cast<unsigned long long>(programKey.family.vertex),
            static_cast<unsigned long long>(programKey.family.fragment),
            static_cast<unsigned long long>(programKey.permutation),
            ShaderKey(programKey.permutation).getPass(),
            static_cast<unsigned long long>(programKey.flow),
            programKey.target);
    T8_LOG_ERROR("GetShader miss: family 0x%016llX:0x%016llX key 0x%016llX (pass=%d) flow=%llu target=%u",
                 static_cast<unsigned long long>(programKey.family.vertex),
                 static_cast<unsigned long long>(programKey.family.fragment),
                 static_cast<unsigned long long>(programKey.permutation),
                 ShaderKey(programKey.permutation).getPass(),
                 static_cast<unsigned long long>(programKey.flow),
                 programKey.target);
    return nullptr;
  }
  ShaderBase * BaseDriver::GetShaderIdx(int id)
  {
    if (id < 0 || id >= (int)m_shaders.size()) {
      T8_LOG_ERROR("GetShaderIdx: invalid id %d (size=%d)", id, (int)m_shaders.size());
      return nullptr;
    }

    return m_shaders[id];
  }
  Texture * BaseDriver::GetTexture(int id)
  {
    if (id < 0 || id >= (int)Textures.size()) {
      T8_LOG_ERROR("GetTexture: invalid id %d (size=%d)", id, (int)Textures.size());
      return 0;
    }

    return Textures[id];
  }
  int BaseDriver::FindTextureByResourceKey(const std::string& key) const
  {
    if (key.empty()) return -1;
    for (std::size_t i = 0; i < Textures.size(); ++i) {
      const Texture* texture = Textures[i];
      if (texture && texture->resourceKey == key) return static_cast<int>(i);
    }
    return -1;
  }
  ResourceTableStats BaseDriver::GetResourceTableStats() const
  {
    ResourceTableStats stats;
    stats.textureSlots = Textures.size();
    for (const Texture* texture : Textures) if (texture) ++stats.liveTextures;
    stats.shaderSlots = m_shaders.size();
    for (const ShaderBase* shader : m_shaders) if (shader) ++stats.liveShaders;
    stats.renderTargetSlots = RTs.size();
    for (const BaseRT* rt : RTs) if (rt) ++stats.liveRenderTargets;
    return stats;
  }
  void BaseDriver::RecordFrameSlotWaitTelemetry(double elapsedMs) {
    if (!(elapsedMs > 0.0)) return;
    static const auto scope = RuntimeTelemetry::RegisterScope("gpu.frame_slot_wait");
    if (RuntimeTelemetry::IsFrameActive()) {
      RuntimeTelemetry::RecordScope(scope, elapsedMs);
      return;
    }
    m_pendingFrameSlotWaitMs += elapsedMs;
    m_hasPendingFrameSlotWaitTelemetry = true;
  }

  void BaseDriver::PublishPendingFrameSlotWaitTelemetry() {
    if (!m_hasPendingFrameSlotWaitTelemetry) return;
    // The early slot wait runs between telemetry frames, and an offscreen benchmark fast path
    // (or a host with no telemetry frame at all) calls BeginFrame before any frame/token is
    // active; RecordScope would silently discard the sample. Keep it pending until a detailed
    // telemetry frame is active, then record it once.
    if (!RuntimeTelemetry::IsFrameActive()) return;
    const double elapsedMs = m_pendingFrameSlotWaitMs;
    m_pendingFrameSlotWaitMs = 0.0;
    m_hasPendingFrameSlotWaitTelemetry = false;
    static const auto scope = RuntimeTelemetry::RegisterScope("gpu.frame_slot_wait");
    RuntimeTelemetry::RecordScope(scope, elapsedMs);
  }

  void BaseDriver::DestroyShaders()
  {
    // Every backend's DestroyDriver() calls DestroyShaders() after its last GPU
    // work and before destroying the device, Vulkan allocator or WebGPU context/state.
    // The shared frame constant buffers are process-global GPU objects and must not
    // outlive the backend that created them.
    RenderMesh::SharedFrameConstants::ReleaseAll();
    for (unsigned int i = 0; i < m_shaders.size(); i++) {
      if (!m_shaders[i])
        continue;
      OnShaderDestroying(*m_shaders[i]);
      m_shaders[i]->release();
      m_shaders[i] = nullptr;
    }
    m_shaders.clear();
    m_shaderPrograms.Clear();
    m_unkeyedShaderPrograms.clear();
  }
  void BaseDriver::DestroyRTs()
  {
    for (unsigned int i = 0; i < RTs.size(); i++) {
      BaseRT *pRT = RTs[i];
      if (!pRT)
        continue;
      pRT->release();
      pRT = nullptr;
    }
    RTs.clear();
    // Offscreen targets live in RTs too; drop their handles so the next
    // BeginFrame/Clear recreates them instead of pointing at unrelated RTs
    // allocated by a new render graph (offscreen T8ditor/loading progress).
    CurrentRT = -1;
    m_offscreenRTs.clear();
    m_offscreenWidth = 0;
    m_offscreenHeight = 0;
    m_offscreenFrameIndex = 0;
    m_offscreenFrameCounter = 0;
  }
  int BaseDriver::CreateTechnique(std::string path)
  {
    int i = 0;
    for (auto &it : m_techniques) {
      if (it->info.m_path == path)
        return i;
      i++;
    }
    m_techniques.push_back(std::move(new Technique(path)));
	return (int)m_techniques.size();
  }
  void BaseDriver::PushRT(int id)
  {
    if (id < 0 || id >= (int)RTs.size() || !RTs[id])
      return;
    if (!T8DeviceContext) {
      T8_LOG_ERROR("[BaseDriver] PushRT(%d): device context is null", id);
      return;
    }

    if (IsCurrentOffscreenTarget() && CurrentRT != id)
      CurrentRT = -1;

    if (CurrentRT >= 0 && CurrentRT != id)
      PopRT();

    T8_LOG_TRACE("[BaseDriver] PushRT(%d) colors=%d %dx%d", id, RTs[id]->number_RT, RTs[id]->w, RTs[id]->h);
    CurrentRT = id;
    RTs[id]->Set(*T8DeviceContext);
#ifdef T850_RENDER_TRACE
    if (T8_TRACE_ACTIVE()) {
      int rid = g_renderTracer->RegisterRT(RTs[id], nullptr, id);
      g_renderTracer->EvPushRT(rid, false);
    }
    RefreshTracePendingRenderState();
#endif
  }

  void BaseDriver::PushRTLoad(int id)
  {
    if (id < 0 || id >= (int)RTs.size() || !RTs[id])
      return;
    if (!T8DeviceContext) {
      T8_LOG_ERROR("[BaseDriver] PushRTLoad(%d): device context is null", id);
      return;
    }

    if (IsCurrentOffscreenTarget() && CurrentRT != id)
      CurrentRT = -1;

    if (CurrentRT >= 0 && CurrentRT != id)
      PopRT();

    T8_LOG_TRACE("[BaseDriver] PushRTLoad(%d) colors=%d %dx%d", id, RTs[id]->number_RT, RTs[id]->w, RTs[id]->h);
    CurrentRT = id;
    RTs[id]->SetLoad(*T8DeviceContext);
#ifdef T850_RENDER_TRACE
    if (T8_TRACE_ACTIVE()) {
      int rid = g_renderTracer->RegisterRT(RTs[id], nullptr, id);
      g_renderTracer->EvPushRT(rid, true);
    }
    RefreshTracePendingRenderState();
#endif
  }
  Technique * BaseDriver::GetTechnique(int id)
  {
    if (id < (int)m_techniques.size())
      return m_techniques[id];
    return nullptr;
  }
  void BaseDriver::DestroyRT(int id)
  {
    if (id < 0 || id >= (int)RTs.size())
      return;

    if (RTs[id] != nullptr) {
      RTs[id]->release();
      RTs[id] = nullptr;
    }
  }
  void BaseDriver::DestroyTextures()
  {
    for (unsigned int i = 0; i < Textures.size(); i++) {
      if (Textures[i]) {
        Textures[i]->release();
        Textures[i] = nullptr;
      }
    }
    Textures.clear();
    m_generatedIBLCache.skyClaimCounts.clear();
    m_generatedIBLCache.claimSkies.clear();
    m_generatedIBLCache.nextClaimId = 1;
  }
  void BaseDriver::DestroyTexture(int id)
  {
    if (id < (int)Textures.size() && id >= 0) {
      if (Textures[id] != nullptr) {
        Textures[id]->release();
        Textures[id] = nullptr;
      }
    }
  }
  void BaseDriver::DestroyTechniques()
  {
    for (auto &it : m_techniques) {
      it->release();
      delete it;
    }
    m_techniques.clear();
  }
  void BaseDriver::DestroyTechnique(int id)
  {
    if (id >= 0 && id < (int)m_techniques.size()) {
      if (m_techniques[id] != nullptr) {
        m_techniques[id]->release();
        m_techniques[id] = nullptr;
      }
    }
  }
  void BaseDriver::DestroyShader(int id)
  {
    if (id >= 0 && id < (int)m_shaders.size()) {
      if (m_shaders[id] != nullptr) {
        ShaderBase* shader = m_shaders[id];
        if (shader->key.isValid()) {
          m_shaderPrograms.Erase(shader->programKey);
        } else {
          for (auto it = m_unkeyedShaderPrograms.begin(); it != m_unkeyedShaderPrograms.end();) {
            if (it->second.shader == shader) it = m_unkeyedShaderPrograms.erase(it);
            else ++it;
          }
        }
        OnShaderDestroying(*shader);
        shader->release();
        m_shaders[id] = nullptr;
      }
    }
  }
  int BaseDriver::CreateTexture(std::string path)
  {
    int firstFreeSlot = -1;
    for (unsigned int i = 0; i < Textures.size(); i++) {
      if (Textures[i] == nullptr) {
        if (firstFreeSlot < 0) firstFreeSlot = i;
        continue;
      }
      if (Textures[i]->filepath == "Textures/" + path) {
        return i;
      }
    }
    if (!BaseDriverHasDevice("CreateTexture"))
      return -1;
    LoadingProgress::SetCurrent("Loading texture", path, "Creating GPU texture");
    LoadingProgress::ScopedStep loadingStep("Loading texture", path, 0.8f, false);
    Texture *pTex = T8Device->CreateTexture(path);
    if (!pTex) {
      T8_LOG_ERROR("Texture creation failed: '%s'", path.c_str());
      return -1;
    }
    int retIdx;
    if (firstFreeSlot >= 0) {
      Textures[firstFreeSlot] = pTex;
      T8_LOG_DEBUG("Texture created: '%s' -> slot %d (%dx%d)", path.c_str(), firstFreeSlot, pTex->x, pTex->y);
      retIdx = firstFreeSlot;
    } else {
      Textures.push_back(pTex);
      T8_LOG_DEBUG("Texture created: '%s' -> slot %d (%dx%d)", path.c_str(), (int)(Textures.size()-1), pTex->x, pTex->y);
      retIdx = static_cast<int>(Textures.size() - 1);
    }
    T8_TRACE_REGISTER_TEXTURE(pTex, "tex2d");
    return retIdx;
  }

  int BaseDriver::CreateTextureFromMemory(const std::string& key, const unsigned char* data,
                                          int width, int height, int channels)
  {
    if (key.empty() || !data || width <= 0 || height <= 0 || channels <= 0) {
      T8_LOG_ERROR("CreateTextureFromMemory: invalid request key='%s' size=%dx%d channels=%d",
                   key.c_str(), width, height, channels);
      return -1;
    }

    int firstFreeSlot = -1;
    for (unsigned int i = 0; i < Textures.size(); ++i) {
      if (!Textures[i]) {
        if (firstFreeSlot < 0) firstFreeSlot = static_cast<int>(i);
        continue;
      }
      if (Textures[i]->filepath == key) return static_cast<int>(i);
    }

    if (!BaseDriverHasDevice("CreateTextureFromMemory"))
      return -1;
    Texture* texture = T8Device->CreateTextureFromMemory(
      data, width, height, channels, key);
    if (!texture) {
      T8_LOG_ERROR("Memory texture creation failed: '%s'", key.c_str());
      return -1;
    }
    texture->filepath = key;

    const int textureId = firstFreeSlot >= 0
      ? firstFreeSlot
      : static_cast<int>(Textures.size());
    if (firstFreeSlot >= 0) Textures[firstFreeSlot] = texture;
    else Textures.push_back(texture);

    T8_LOG_DEBUG("Memory texture created: '%s' -> slot %d (%dx%d)",
                 key.c_str(), textureId, width, height);
    T8_TRACE_REGISTER_TEXTURE(texture, "tex2d");
    return textureId;
  }

  int BaseDriver::CreateCubeMap(const unsigned char * buff, int w, int h)
  {
    if (!BaseDriverHasDevice("CreateCubeMap"))
      return -1;
    Texture *pTex = T8Device->CreateCubeMap(buff,w,h);
    if (!pTex)
      return -1;
    int firstFreeSlot = -1;
    for (unsigned int i = 0; i < Textures.size(); ++i) {
      if (!Textures[i]) { firstFreeSlot = static_cast<int>(i); break; }
    }
    const int slot = firstFreeSlot >= 0 ? firstFreeSlot : static_cast<int>(Textures.size());
    if (firstFreeSlot >= 0) Textures[firstFreeSlot] = pTex;
    else Textures.push_back(pTex);
    T8_TRACE_REGISTER_TEXTURE(pTex, "cubemap");
    return slot;
  }
  int BaseDriver::CreateFloatTexture(int w, int h, const float* data)
  {
    if (!BaseDriverHasDevice("CreateFloatTexture"))
      return -1;
    Texture *pTex = T8Device->CreateFloatTexture(w, h, data);
    if (!pTex)
      return -1;
    int firstFreeSlot = -1;
    for (unsigned int i = 0; i < Textures.size(); ++i) {
      if (!Textures[i]) { firstFreeSlot = static_cast<int>(i); break; }
    }
    const int slot = firstFreeSlot >= 0 ? firstFreeSlot : static_cast<int>(Textures.size());
    if (firstFreeSlot >= 0) Textures[firstFreeSlot] = pTex;
    else Textures.push_back(pTex);
    T8_LOG_DEBUG("Float texture created -> slot %d (%dx%d)", slot, w, h);
    T8_TRACE_REGISTER_TEXTURE(pTex, "float2d");
    return slot;
  }
  int BaseDriver::CreateFloatCubeMap(int size, int mipCount, const float* data)
  {
    if (!BaseDriverHasDevice("CreateFloatCubeMap"))
      return -1;
    Texture *pTex = T8Device->CreateFloatCubeMap(size, mipCount, data);
    if (!pTex)
      return -1;
    int firstFreeSlot = -1;
    for (unsigned int i = 0; i < Textures.size(); ++i) {
      if (!Textures[i]) { firstFreeSlot = static_cast<int>(i); break; }
    }
    const int slot = firstFreeSlot >= 0 ? firstFreeSlot : static_cast<int>(Textures.size());
    if (firstFreeSlot >= 0) Textures[firstFreeSlot] = pTex;
    else Textures.push_back(pTex);
    T8_LOG_DEBUG("Float cubemap created -> slot %d (%dx%d mips=%d)", slot, size, size, mipCount);
    T8_TRACE_REGISTER_TEXTURE(pTex, "floatcube");
    return slot;
  }
  int BaseDriver::CreateShader(std::string src_vs, std::string src_fs, ShaderKey key, const std::string& vs_name, const std::string& fs_name)
  {
    const uint32_t targetId = GetShaderProgramTargetId();
    if (targetId != 0) {
      // Target-qualified programs record the active target in permutation manifests.
      ShaderPermutationDump::SetTarget(GetActiveProfileTarget().name);
    }
    const ShaderProgramFlow flow = GetShaderProgramFlow();
    const ShaderProgramKey programKey{
      IdentifyShaderFamily(src_vs, src_fs, vs_name, fs_name), key.bits, flow, targetId};
    std::string unkeyedCacheKey;
    if (key.isValid()) {
      if (ShaderBase* cached = m_shaderPrograms.Find(programKey)) {
        // Already compiled — find its index
        for (int i = 0; i < (int)m_shaders.size(); i++) {
          if (m_shaders[i] == cached)
            return i;
        }
      }
    } else {
      unkeyedCacheKey = BuildUnkeyedShaderCacheKey(
          src_vs, src_fs, vs_name, fs_name, static_cast<uint64_t>(flow), targetId);
      const auto it = m_unkeyedShaderPrograms.find(unkeyedCacheKey);
      if (it != m_unkeyedShaderPrograms.end()) {
        if (it->second.shader && it->second.index >= 0 &&
            it->second.index < static_cast<int>(m_shaders.size()) &&
            m_shaders[it->second.index] == it->second.shader) {
          return it->second.index;
        }
        m_unkeyedShaderPrograms.erase(it);
      }
    }
    const std::string shaderName =
      (!vs_name.empty() || !fs_name.empty())
        ? (vs_name + " / " + fs_name)
        : std::string("runtime shader");
    if (!BaseDriverHasDevice("CreateShader"))
      return -1;
    LoadingProgress::SetCurrent("Compiling shader", shaderName, "Creating API shader/pipeline state");
    LoadingProgress::ScopedStep loadingStep("Compiling shader", shaderName, 0.45f, false);
    ShaderBase* shader = T8Device->CreateShader(src_vs, src_fs, key, vs_name, fs_name);
    if (shader != nullptr) {
      shader->programKey = programKey;
      m_shaders.push_back(shader);
      int idx = static_cast<int>(m_shaders.size() - 1);
      if (key.isValid()) {
        m_shaderPrograms.Insert(programKey, shader);
        T8_LOG_DEBUG("Shader compiled: key=0x%016llX pass=%d -> idx %d", static_cast<unsigned long long>(key.bits), key.getPass(), idx);
      } else {
        m_unkeyedShaderPrograms.emplace(std::move(unkeyedCacheKey), UnkeyedShaderEntry{shader, idx});
        T8_LOG_DEBUG("Shader compiled (source-keyed): idx %d name='%s / %s'", idx, vs_name.c_str(), fs_name.c_str());
      }
      T8_TRACE_REGISTER_SHADER(shader, key.bits, vs_name, fs_name);
      return idx;
    }
    T8_LOG_ERROR("Shader compilation FAILED: key=0x%016llX pass=%d", static_cast<unsigned long long>(key.bits), key.getPass());
    return -1;
  }
  int BaseDriver::CreateRT(int nrt, int cf, int df, int w, int h,
                           bool genMips, bool allowStorage)
  {
    if (w == 0)
      w = width;
    if (h == 0)
      h = height;
    std::string diagnostic;
    if (!ValidateRenderTarget(nrt, cf, df, w, h, genMips, {}, diagnostic)) {
      T8_LOG_ERROR("%s", diagnostic.c_str());
      return -1;
    }
    if (!BaseDriverHasDevice("CreateRT"))
      return -1;
    LoadingProgress::ScopedStep loadingStep(
      "Creating render target",
      std::to_string(w) + "x" + std::to_string(h) + " (" + std::to_string(nrt) + " color)",
      0.3f);
    BaseRT	*pRT = T8Device->CreateRT(nrt,cf,df,w,h,genMips,allowStorage);
    if (pRT!= nullptr) {
      pRT->number_RT = nrt;
      for (std::size_t i = 0; i < RTs.size(); ++i) {
        if (!RTs[i]) {
          RTs[i] = pRT;
          T8_LOG_DEBUG("RenderTarget created: reused handle %d (%dx%d, %d color attachments)", (int)i, w, h, nrt);
          T8_TRACE_REGISTER_RT(pRT, nullptr, (int)i);
          return static_cast<int>(i);
        }
      }
      RTs.push_back(pRT);
      T8_LOG_DEBUG("RenderTarget created: handle %d (%dx%d, %d color attachments)", (int)(RTs.size()-1), w, h, nrt);
      T8_TRACE_REGISTER_RT(pRT, nullptr, (int)(RTs.size() - 1));
      return static_cast<int>(RTs.size() - 1);
    }
    return -1;
  }
  int BaseDriver::CreateRT(int nrt, const std::vector<int>& perColorFormats, int df, int w, int h,
                           bool genMips, bool allowStorage)
  {
    if (w == 0) w = width;
    if (h == 0) h = height;
    const int cf = perColorFormats.empty() ? BaseRT::RGBA8 : perColorFormats[0];
    std::string diagnostic;
    if (!ValidateRenderTarget(nrt, cf, df, w, h, genMips, perColorFormats, diagnostic)) {
      T8_LOG_ERROR("%s", diagnostic.c_str());
      return -1;
    }
    if (!BaseDriverHasDevice("CreateRT"))
      return -1;
    LoadingProgress::ScopedStep loadingStep(
      "Creating render target",
      std::to_string(w) + "x" + std::to_string(h) + " (" + std::to_string(nrt) + " color)",
      0.3f);
    BaseRT* pRT = T8Device->CreateRT(nrt, cf, df, w, h, genMips, allowStorage);
    if (pRT) {
      // Reload with per-attachment formats
      pRT->DestroyAPIRT();
      if (!pRT->LoadRT(nrt, perColorFormats, df, w, h, genMips)) {
        pRT->release();
        return -1;
      }
      for (std::size_t i = 0; i < RTs.size(); ++i) {
        if (!RTs[i]) {
          RTs[i] = pRT;
          T8_LOG_DEBUG("RenderTarget created (per-format): reused handle %d (%dx%d, %d colors)", (int)i, w, h, nrt);
          T8_TRACE_REGISTER_RT(pRT, nullptr, (int)i);
          return static_cast<int>(i);
        }
      }
      RTs.push_back(pRT);
      T8_LOG_DEBUG("RenderTarget created (per-format): handle %d (%dx%d, %d colors)", (int)(RTs.size()-1), w, h, nrt);
      T8_TRACE_REGISTER_RT(pRT, nullptr, (int)(RTs.size() - 1));
      return static_cast<int>(RTs.size() - 1);
    }
    return -1;
  }
  void BaseDriver::ModifyRT(int RTID, int nrt, int cf, int df, int w, int h, bool genMips)
  {
    if (w == 0)
      w = width;
    if (h == 0)
      h = height;
    std::string diagnostic;
    if (RTID < 0 || RTID >= static_cast<int>(RTs.size()) ||
        !ValidateRenderTarget(nrt, cf, df, w, h, genMips, {}, diagnostic)) {
      T8_LOG_ERROR("[ModifyRT] invalid target=%d %s", RTID, diagnostic.c_str());
      return;
    }
    if (!BaseDriverHasDevice("ModifyRT"))
      return;
    BaseRT	*pRT = T8Device->CreateRT(nrt, cf, df, w, h, genMips);
    if (!pRT) return;
    pRT->number_RT = nrt;
    DestroyRT(RTID);
    RTs[RTID] = pRT;
  }

  RenderTargetLayout BaseDriver::GetRenderTargetLayout() const {
    RenderTargetLayout layout;
    if (CurrentRT < 0) {
      layout.surface = true;
      layout.colorCount = 1;
      layout.colorFormats[0] = SurfaceColorFormat();
      layout.depthFormat = BaseRT::F32;
      return layout;
    }
    if (CurrentRT >= static_cast<int>(RTs.size()) || !RTs[CurrentRT]) return layout;
    const auto& target = *RTs[CurrentRT];
    if (target.number_RT < 0 || target.number_RT > static_cast<int>(layout.colorFormats.size())) return layout;
    layout.colorCount = static_cast<unsigned>(target.number_RT);
    for (unsigned attachment = 0; attachment < layout.colorCount; ++attachment) {
      const int format = target.perColorFormats.empty() ? target.color_format : target.perColorFormats[attachment];
      layout.colorFormats[attachment] = format == BaseRT::RGB8 ? BaseRT::RGBA8 : format;
    }
    if (target.pDepthTexture)
      layout.depthFormat = target.depth_format == BaseRT::FD16 ? BaseRT::FD16 : BaseRT::F32;
    return layout;
  }

  bool BaseDriver::IsOffscreenEnabled() const {
    return g_config.flags.offscreen;
  }

  bool BaseDriver::IsOffscreenDebugEnabled() const {
    return g_config.flags.offscreen && g_config.flags.offscreenDebug;
  }

  bool BaseDriver::EnsureOffscreenTargets() {
    if (!IsOffscreenEnabled())
      return false;

    const int targetWidth = width > 0 ? width : g_config.width;
    const int targetHeight = height > 0 ? height : g_config.height;
    if (!m_offscreenRTs.empty() && m_offscreenWidth == targetWidth && m_offscreenHeight == targetHeight)
      return true;

    DestroyOffscreenTargets();
    m_offscreenWidth = targetWidth;
    m_offscreenHeight = targetHeight;
    m_offscreenFrameIndex = 0;
    m_offscreenFrameCounter = 0;
    m_offscreenDebugDir.clear();
    m_offscreenDebugTimerStarted = false;

    static constexpr int kOffscreenBufferCount = 3;
    for (int i = 0; i < kOffscreenBufferCount; ++i) {
      int rt = CreateRT(1, BaseRT::RGBA8, BaseRT::F32, targetWidth, targetHeight, false);
      if (rt < 0) {
        T8_LOG_ERROR("[Offscreen] Failed to create offscreen RT %d (%dx%d)", i, targetWidth, targetHeight);
        DestroyOffscreenTargets();
        return false;
      }
      m_offscreenRTs.push_back(rt);
    }

    T8_LOG_INFO("[Offscreen] Created %zu offscreen RTs (%dx%d)", m_offscreenRTs.size(), targetWidth, targetHeight);
    return true;
  }

  void BaseDriver::DestroyOffscreenTargets() {
    if (!m_offscreenRTs.empty() &&
        std::find(m_offscreenRTs.begin(), m_offscreenRTs.end(), CurrentRT) != m_offscreenRTs.end()) {
      CurrentRT = -1;
    }
    for (int rt : m_offscreenRTs) {
      DestroyRT(rt);
    }
    m_offscreenRTs.clear();
    m_offscreenWidth = 0;
    m_offscreenHeight = 0;
    m_offscreenFrameIndex = 0;
  }

  int BaseDriver::GetActiveOffscreenRT() const {
    if (m_offscreenRTs.empty())
      return -1;
    int index = m_offscreenFrameIndex % static_cast<int>(m_offscreenRTs.size());
    return m_offscreenRTs[index];
  }

  bool BaseDriver::IsCurrentOffscreenTarget() const {
    if (CurrentRT < 0 || m_offscreenRTs.empty())
      return false;
    return std::find(m_offscreenRTs.begin(), m_offscreenRTs.end(), CurrentRT) != m_offscreenRTs.end();
  }

  bool BaseDriver::BindOffscreenTarget(bool clear) {
    if (!EnsureOffscreenTargets())
      return false;

    const int rt = GetActiveOffscreenRT();
    if (rt < 0 || rt >= static_cast<int>(RTs.size()) || !RTs[rt])
      return false;
    if (!T8DeviceContext) {
      T8_LOG_ERROR("[BaseDriver] BindOffscreenTarget: device context is null");
      return false;
    }

    CurrentRT = rt;
    if (clear)
      RTs[rt]->Set(*T8DeviceContext);
    else
      RTs[rt]->SetLoad(*T8DeviceContext);

#ifdef T850_RENDER_TRACE
    if (T8_TRACE_ACTIVE()) {
      int rid = g_renderTracer->RegisterRT(RTs[rt], nullptr, rt);
      g_renderTracer->EvPushRT(rid, !clear);
    }
    RefreshTracePendingRenderState();
#endif
    return true;
  }

  void BaseDriver::CompleteOffscreenFrame() {
    if (!IsOffscreenEnabled() || m_offscreenRTs.empty())
      return;

    CurrentRT = -1;
    const int completedRT = GetActiveOffscreenRT();
    ++m_offscreenFrameCounter;

    if (IsOffscreenDebugEnabled() && completedRT >= 0) {
      const auto now = std::chrono::steady_clock::now();
      if (!m_offscreenDebugTimerStarted) {
        m_lastOffscreenDebugDump = now;
        m_offscreenDebugTimerStarted = true;
      } else if (now - m_lastOffscreenDebugDump >= std::chrono::seconds(1)) {
        SaveRTToFile(completedRT, BaseDriver::COLOR0_ATTACHMENT, BuildOffscreenDebugPath(m_offscreenFrameCounter));
        m_lastOffscreenDebugDump = now;
      }
    }

    if (!m_offscreenRTs.empty())
      m_offscreenFrameIndex = (m_offscreenFrameIndex + 1) % static_cast<int>(m_offscreenRTs.size());
  }

  std::string BaseDriver::BuildOffscreenDebugDirectory() {
    if (!m_offscreenDebugDir.empty())
      return m_offscreenDebugDir;

    auto now = std::chrono::system_clock::now();
    std::time_t nowTime = std::chrono::system_clock::to_time_t(now);
    std::tm localTime{};
#ifdef OS_WINDOWS
    localtime_s(&localTime, &nowTime);
#else
    localtime_r(&nowTime, &localTime);
#endif

    std::ostringstream out;
    out << "dumps_" << ApiTag()
        << "_offscreen_f" << m_offscreenFrameCounter << "_"
        << std::put_time(&localTime, "%Y%m%d_%H%M%S");
    m_offscreenDebugDir = out.str();
    std::filesystem::create_directories(m_offscreenDebugDir);
    T8_LOG_INFO("[Offscreen] Debug dumps -> %s/", m_offscreenDebugDir.c_str());
    return m_offscreenDebugDir;
  }

  std::string BaseDriver::BuildOffscreenDebugPath(unsigned long long frameNumber) {
    std::ostringstream file;
    file << BuildOffscreenDebugDirectory()
         << "/RT_Dump_Offscreen_f"
         << std::setw(6) << std::setfill('0') << frameNumber;
    return file.str();
  }
}
