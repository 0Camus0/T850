#pragma once

// Android-only scene identity used for the summary [ERROR] line logged
// when android_main catches an exception (the scene loader may already
// have logged its own [ERROR]; see android.md). Header-only and free of
// g_config / platform headers so the resolution can be host-tested
// without an Android runtime
// (T850/scripts/validation/android_scene_identity_test.cpp).
//
// The returned sceneFile is a non-owning view: either a static default
// literal or a view of the caller's sceneFilePath string. The catch-path
// logger must not allocate a fresh std::string for a second bad_alloc,
// so callers pass the g_config string (whose data() is null-terminated)
// and log sceneFile.data() directly.
//
// Scene indices match the registration order in DayScene/Application.cpp
// (App::InitVars): 0 SandboxScene, 1 DayScene, 2 Quake3Mock,
// 3 RagdollEditor, 4 SceneTemplate, 5 VoxelScene, 6 MinecraftScene,
// 7 BackyardScene, 8 Backyard8Scene.
//
// The default file below is the descriptor each scene loads first when
// g_config.sceneFilePath is empty. Only scenes 0, 2, 4, 5 and 6 honour an
// explicit sceneFilePath as their primary scene file; scenes 1, 3, 7 and 8
// load their fixed descriptor (sceneFilePath is at most a startup profile
// input for 3). When a sceneFilePath was supplied it is reported as-is --
// it is the file the launch asked for -- and the descriptor default is
// used only when the path is empty.

#include <string>
#include <string_view>

namespace t850 {

  struct AndroidSceneIdentity {
    const char* name = "UnknownScene";
    std::string_view sceneFile; // static literal or view of the caller's string
  };

  inline AndroidSceneIdentity ResolveAndroidSceneIdentity(int sceneIndex,
                                                          const std::string& sceneFilePath) {
    struct SceneEntry {
      const char* name;
      const char* defaultFile; // "" = no fixed default (explicit file required)
    };
    static constexpr SceneEntry kScenes[] = {
      {"SandboxScene", "Scenes/SandboxScene.json"},
      {"DayScene", "Scenes/DayScene.json"},
      {"Quake3Mock", "Scenes/Quake3Mock.json"},
      {"RagdollEditor", "Scenes/RagdollEditor.json"},
      {"SceneTemplate", ""},
      {"VoxelScene", "Scenes/VoxelScene.t8scene"},
      {"MinecraftScene", "Scenes/Minecraft.t8scene"},
      {"BackyardScene", "Scenes/BackyardScene.json"},
      {"Backyard8Scene", "Scenes/Backyard8Scene.json"},
    };
    if (sceneIndex < 0 || sceneIndex >= static_cast<int>(sizeof(kScenes) / sizeof(kScenes[0]))) {
      return {"UnknownScene", sceneFilePath.empty() ? std::string_view("(unknown)") : std::string_view(sceneFilePath)};
    }
    const SceneEntry& entry = kScenes[static_cast<size_t>(sceneIndex)];
    if (!sceneFilePath.empty()) {
      return {entry.name, std::string_view(sceneFilePath)};
    }
    if (entry.defaultFile[0] != '\0') {
      return {entry.name, std::string_view(entry.defaultFile)};
    }
    return {entry.name, std::string_view("(no scene file configured)")};
  }

} // namespace t850
