// Host test for the Android android_main error line's scene/file
// resolution. No Android runtime needed: the helper is header-only.
//
// Build (from T850/):
//   c++ -std=c++23 -I Framework/include -o /tmp/android_scene_identity_test \
//       scripts/validation/android_scene_identity_test.cpp
//   /tmp/android_scene_identity_test   # exit 0, "PASS" lines only
#include <core/android/AndroidSceneIdentity.h>

#include <iostream>
#include <string>
#include <string_view>

namespace {
int failures = 0;

void Expect(int scene, const std::string& sceneFilePath, const char* name,
            std::string_view file, const char* label) {
  const t850::AndroidSceneIdentity identity =
      t850::ResolveAndroidSceneIdentity(scene, sceneFilePath);
  if (identity.name == name && identity.sceneFile == file) {
    std::cout << "PASS " << label << '\n';
  } else {
    std::cout << "FAIL " << label << ": got (" << identity.name << ", "
              << identity.sceneFile << ") want (" << name << ", " << file
              << ")\n";
    ++failures;
  }
}
} // namespace

int main() {
  // The reproduced case: scene 5, empty sceneFilePath -> Voxel default.
  Expect(5, "", "VoxelScene", "Scenes/VoxelScene.t8scene", "scene5-default");
  // Backyard profile: scenes 7/8 use their own descriptors.
  Expect(7, "", "BackyardScene", "Scenes/BackyardScene.json", "scene7-default");
  Expect(8, "", "Backyard8Scene", "Scenes/Backyard8Scene.json", "scene8-default");
  Expect(0, "", "SandboxScene", "Scenes/SandboxScene.json", "scene0-default");
  Expect(1, "", "DayScene", "Scenes/DayScene.json", "scene1-default");
  Expect(2, "", "Quake3Mock", "Scenes/Quake3Mock.json", "scene2-default");
  Expect(3, "", "RagdollEditor", "Scenes/RagdollEditor.json", "scene3-default");
  Expect(6, "", "MinecraftScene", "Scenes/Minecraft.t8scene", "scene6-default");
  // Scene 4 has no fixed default: an explicit --sceneFile is required.
  Expect(4, "", "SceneTemplate", "(no scene file configured)", "scene4-no-file");
  // An explicit launch file wins for every scene (the file asked for).
  Expect(5, "Scenes/Q3/q3dm6_mod_3.t8scene", "VoxelScene",
         "Scenes/Q3/q3dm6_mod_3.t8scene", "scene5-explicit");
  Expect(7, "Scenes/VoxelScene.t8scene", "BackyardScene",
         "Scenes/VoxelScene.t8scene", "scene7-explicit");
  // Out-of-range indices stay usable in the log line.
  Expect(99, "", "UnknownScene", "(unknown)", "scene99-default");
  Expect(-1, "Scenes/X.t8scene", "UnknownScene", "Scenes/X.t8scene", "scene-neg-explicit");
  // Scene 4 reports an explicit launch file when one is set.
  Expect(4, "Scenes/ForwardScene.t8scene", "SceneTemplate",
         "Scenes/ForwardScene.t8scene", "scene4-explicit");
  // Scenes with fixed descriptors still report the launched file when set
  // (the scene's own detail usually names the real descriptor it loads).
  Expect(1, "Scenes/X.t8scene", "DayScene", "Scenes/X.t8scene", "scene1-explicit");
  return failures == 0 ? 0 : 1;
}
