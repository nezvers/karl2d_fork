# 3D layer for karl2d (branch `render3d`)

A stylized 3D forward renderer on top of karl2d, living entirely in NEW files so rebasing on upstream stays cheap. Branch
`render3d` is `odin_plug` (upstream + the embed commits, see ODIN_PLUG.md) plus the commits listed here. Every commit subject starts
with `RENDER3D:`. No upstream-owned file is edited: `git diff --stat odin_plug..render3d` must list only the files below.

## Files

| File | What |
|---|---|
| `render3d_types.odin` | `R3d_Vertex` (48 bytes: position, normal, uv, colour, joints, weights, outline normal), `R3d_Instance` (8 float4 = 128 bytes), `R3d_Camera`, `R3d_Environment`, `R3d_Material`, `R3d_Globals`/`R3d_Material_Constants` (GPU layouts, size asserted) |
| `render3d_math.odin` | reverse-Z perspective/ortho for either backend clip range, look-at, TRS, instance helpers |
| `render3d_mesh_builders.odin` | cube, plane, sphere, cylinder with smoothed outline normals |
| `render3d.odin` | public API: `r3d_init/shutdown`, `r3d_mesh_create*`, `r3d_mesh_update_vertices` (new vertices for a range of a mesh, for a pose made on the CPU; D3D11 vertex buffers are DEFAULT, not IMMUTABLE, for it), `r3d_begin_scene/end_scene`, `r3d_draw`, `r3d_draw_one`, `r3d_read_pixels`, `r3d_read_pixels_into`, `r3d_read_pixels_float`, `r3d_timer_begin/end/read`, stats |
| `render3d_shadow.odin` | sun shadows: `r3d_shadow_fit` places one orthographic light camera around the view from the near plane to `R3d_Shadow.distance`, its centre snapped to whole texels; `r3d_shadow_settings` gives the defaults |
| `render3d_lights.odin` | clustered lights: 16x9x24 view clusters (tiles in x/y, logarithmic depth slices), `r3d_bin_lights` lists the lights per cluster (conservative: sphere bounds projected through the view-projection, camera-plane overlap covers the whole tile range), `r3d_pack_lights`; three RGBA32F data textures (lights, cluster offset/count, packed indices) read by the pixel shader; up to 1,024 point/spot lights, 96 per cluster |
| `render3d_tween.odin` | per-instance tweens: `r3d_instance_tween` writes (from, to, start, duration, easing, effect, loop, phase) into the instance once; the shader evaluates it from the global time (effects: scale, fade, rise, flash); CPU mirror of the easing formulas |
| `render3d_cull.odin` | frustum from the view-projection (both clip ranges), sphere tests, `r3d_cull_instances` into a caller slice with an optional distance limit |
| `render3d_backend_interface.odin` | `R3d_Backend_Interface`: mesh, begin/end pass, begin/end shadow pass, instanced draw, read_pixels |
| `render3d_backend_chooser.odin` | picks the 3D backend from `RENDER_BACKEND_NAME` (backends without a 3D implementation use the nil one) |
| `render3d_shaders/r3d_common.glsl`, `r3d_common_d3d11.hlsl` | what every 3D shader shares, the built-in and the custom ones: macros, the `Globals` and `Material` blocks, samplers, vertex input, instance helpers (`fetch_instance`, `transform_point`, `transform_direction`, `tween_value`, `wind_offset`); the backend puts it in front of the shader text |
| `render3d_backend_d3d11.odin` + `render3d_shaders/r3d_mesh_d3d11.hlsl` | D3D11: own shaders, retained vertex/index buffers, instance data texture bound to the VERTEX stage, own rasterizer/depth states |
| `render3d_backend_gl.odin` + `render3d_shaders/r3d_mesh.glsl` | desktop GL: the same design, uniform blocks, VAO per mesh, `glDrawElementsInstanced`; restores the GL states the karl2d GL backend assumes |
| `render3d_backend_webgl.odin` | WebGL2 (html5): same source and shader file (GLSL ES 3.00 header), WebGL binding types |
| `render3d_backend_nil.odin` | headless: counts passes, draws, instances, triangles |
| `render3d_internal.odin` | the one place that asks karl2d for its state |
| `examples_3d/surface` | emissive color and map, occlusion map, metal and roughness, alpha blend in three modes (alpha, premultiplied, additive panes of one glass), double sided parts (`R3d_Material.emissive`, `emissive_map`, `occlusion_map`, `occlusion_strength`, `metal`, `metallic`, `roughness`, `metal_map`, `blend`, `double_sided`, `nearest` (point sampling of every material texture, repeating, for a retro look); texture units 7, 8, 9, material constants 208 bytes; the metal look is a Blinn Phong highlight, occlusion lowers the shade floor, blend draws without depth writes, the caller orders blended draws far to near) |
| `examples_3d/custom_shader` | a custom shader (`r3d_shader_create`, GLSL and HLSL text next to the example) on 49 instanced spheres drawn from a persistent instance buffer (written once, in two runs): `material.user` colors, the instance's free texel 6, the global time; compared D3D11 against GL against html5 like the others |
| `examples_3d/lights` | 256 coloured point lights and 4 spot lights, one forward pass; HUD shows cluster entries |
| `examples_3d/foliage_wind` | 8,100 trees in ONE draw call: wind sway in the vertex shader (material `wind_weight`/`wind_height`, globals wind block), grow-in tweens on the GPU, CPU culling; same screenshot mode as toon_scene |
| `examples_3d/toon_scene` | toon + rim + outline + fog + sun shadows, 64 cubes in one draw call, the world drawn by one proc for the shadow map and for the scene; `-define:R3D_SCREENSHOT=out.png -define:R3D_FRAMES=30` writes a PNG and exits |
| `tools/render3d_check` | the fork's own checking tool (`odin run tools/render3d_check`, `-- --quick` for type checks and tests only, `-- --no-web` to skip the browser): type checks of every example for D3D11, GL, macOS and html5, `tests/render3d`, D3D11-vs-GL screenshot comparison, html5 capture with headless Edge/Chrome compared at a coarse grid; its output files go to `tools/render3d_check/out` (ignored) |
| `tests/render3d` | winding, reverse-Z for both clip ranges, look-at, instance rows, outline normals, a custom shader's life cycle, instance buffers and their row pieces, the shadow fit and pass (20 tests, `odin test tests/render3d -define:KARL2D_RENDER_BACKEND=nil -define:KARL2D_AUDIO_BACKEND=nil`) |

## Upstream symbols the layer uses (what a rebase can break)

All reached through `get_internal_state()` (ODIN_PLUG hook) or because the layer is in `package karl2d`:
`State.{depth_test, rb, rb_state, textures, current_render_target, current_render_target_width/height, draw_call_changes}`,
`Render_Backend_Interface.{get_depth_clip_range, create_render_texture}`, `Texture_Object.rb_texture`, `draw_current_batch`,
`DRAW_CALL_CHANGE_ALL`, `get_screen_width/height`, `get_time`, `get_frame_time`, `RENDER_BACKEND_NAME`, `Handle`, `Color`, `Vec2/3`, `Mat4`,
`Render_Backend_Texture`, `Render_Target_Handle`, `RENDER_TARGET_NONE`, `TEXTURE_NONE`.
D3D11 backend only: `D3D11_State.{device, device_context, framebuffer, framebuffer_view, depth_buffer_view, render_targets, textures, anti_alias, width, height}`,
`D3D11_Render_Target.{render_target_view, depth_buffer_view, width, height}`, `D3D11_Texture.view`, `d3d11_check`, `d3d11_log_messages`.

## Using it

- `Init_Options.depth_test = true` is required (the layer shares karl2d's depth buffer, which uses GREATER_EQUAL with a clear of 0; the 3D projection is reversed-Z to match).
- Frame: `k2.clear(...)`, `r3d_begin_scene(camera, environment)`, `r3d_draw(...)`, `r3d_end_scene()`, then 2D with `k2.set_z(1)` so the HUD is in front of the 3D depth values.
- `r3d_begin_scene` flushes the 2D batch first; `r3d_end_scene` unbinds what the layer bound and karl2d re-sets all of its own state on the next 2D draw.
- One draw call per mesh+material for any number of instances (capacity set by `r3d_init(max_instances)`, default 16384).

## Status (milestones of the plan)

M0, M1, M2 and M3 done on D3D11, GL and WebGL2 (M2: global wind block, per-instance tween parameters evaluated on the GPU, `R3d_Environment.time_override` for deterministic frames, instance culling, foliage example; M3: clustered point/spot lights with toon banding per light, `r3d_begin_scene(camera, environment, lights)`, `r3d_light_stats`). M1: toon bands (or ramp texture), rim light, specular blob, hemisphere ambient, fog, inverted-hull outline with constant screen width, albedo texture / vertex colour / cutout, normal map (`R3d_Material.normal_map`, `normal_scale`: texture unit 6 / t6, the tangent frame comes from the screen derivatives of the position and the uv in the pixel shader, so no tangent in the vertex and one frame per triangle), instancing through a vertex-fetched data texture.
Verified: the same deterministic frame of `toon_scene` rendered by D3D11 and by GL (both examples) differs by a mean of 0.00 of 255 (`odin run tools/render3d_check` builds both, runs them and compares), and the html5 build rendered by headless Edge/Chrome matches D3D11 at a coarse 48x27 grid (mean 0.93 of 255 for toon_scene, 0.18 for foliage_wind, 0.30 for lights).
Sun shadows (`R3d_Environment.shadow`) on D3D11, GL and WebGL2, see below.
Not done yet: shadows of point and spot lights, runtime AO, GPU skinning, post-effect examples, more examples.

## Sun shadows

Two kinds, both one hardware compare per pixel (bilinear 2x2 PCF in the sampler). `.Simple` is the fast one: one depth map fitted to the view up to `distance`. `.Cascaded` splits the view into up to four slices (PSSM: `split_lambda` blends logarithmic and uniform splits, from `split_near` to `distance`) with a map of its own each, in the quadrants of one texture: sharp near, wide far, the casters drawn once per cascade. `soft = true` reads either with the 16 tap 7x7 kernel of the Box3D samples instead (16 compares, a penumbra of about 7 texels; farther cascades use a smaller kernel in texels so the blur stays the same in the world, and a larger normal offset).

- `environment.shadow = {mode = .Simple, distance = 30, size = 2048, strength = 1}` or `{mode = .Cascaded, distance = 60, size = 4096, cascades = 4, split_near = camera near, split_lambda = 0.5}` (zeros mean these defaults, `size` is the whole texture, a cascade gets a quadrant; `.Off` is the default and costs nothing).
- `r3d_scene_globals()` gives the globals of the current scene pass (what a custom shader reads; `sun_shadow_kernel.x` is 1 with `soft`).
- Frame: `if k2.r3d_shadow_begin(camera, environment) { for c in 0 ..< k2.r3d_shadow_cascades() { k2.r3d_shadow_cascade(c); draw the casters with r3d_draw* }; k2.r3d_shadow_end() }`, then `r3d_begin_scene(camera, environment)` with the same environment reads the map; `r3d_end_scene` consumes it. `.Simple` has one cascade and `r3d_shadow_begin` already selected it, so drawing the casters once without the loop is the same. `r3d_shadow_cascade` sets the viewport of its quadrant (nothing a caster draws reaches a neighbour) and the light camera. `r3d_shadow_begin` returns false when shadows are off or the map could not be made: then skip the caster draws.
- The shadow pass draws depth only with no culling (thin and open meshes cast too), honours cutout (`flags.z`) and the alpha tween, skips blended materials and outlines; a custom shader is drawn with its own program (its fragment output is ignored, keep its vertex positions the same as in the main pass).
- The map is a depth texture: GL `DEPTH_COMPONENT32F`, WebGL2 `DEPTH_COMPONENT24`, D3D11 `R32_TYPELESS` with a D32 view and an R32 view; it is sampled at texture unit 10 / `t10` with a compare sampler (GREATER_EQUAL for the reverse-Z, `s3` on D3D11). It is made once at 1x1 and resized when `size` changes.
- Bias: a constant half texel in depth plus a normal offset of 1.5 texels scaled by the sine of the light angle, per cascade. A pixel takes the first cascade whose split lies beyond its view depth and blends into the next one over the last 10 % of its slice. Shadows fade out over the last 10 % of the map's reach along the view (the far side of the sphere around the view slice; never before `distance`): a sample at 35 m of view depth with a 30 m distance is still inside the map, and box3d_physics' own SIMPLE mode shadows it too.
- The built-in shader lowers the sun term to the half lambert floor of the toon bands where the pixel is shadowed, and removes the specular blob and the metal highlight there. A custom shader calls `float r3d_sun_shadow(world, surface_normal, n_dot_l, view_depth)` (GLSL fragment stage and HLSL; 1 lit, 0 shadowed, 1 when shadows are off), or builds a kernel of its own: `int r3d_sun_shadow_cascade(view_depth)` picks the cascade, `vec4 r3d_sun_shadow_coord(cascade, world)` gives the map coordinate inside its quadrant (xy), the depth to compare with the layer's bias (z) and whether the point is inside the cascade (w), and each tap is one `textureLod(shadow_map, vec3(uv, z), 0.0)` / `shadow_map.SampleCmpLevelZero(shadow_smp, uv, z)`. The globals carry `sun_shadow_matrices[4]`, `sun_shadow_info` (cascade count, one texel of the whole map in uv, the quadrant scale 0.5 or 1, strength), `sun_shadow_params` (clip z min/max, fade start, fade end), `sun_shadow_splits` (the view depth where each cascade ends), `sun_shadow_texels` (the world size of a texel per cascade) and `sun_shadow_biases` (the layer's depth bias per cascade).

## Custom shaders

`R3d_Shader` is a shader of the caller's, for what is specific to an application (impostor cards, a dissolve, a toon variant of its own): the layer keeps one built-in shader and no per feature modes. `r3d_shader_create(R3d_Shader_Source{glsl, hlsl})` after `r3d_init`, `material.shader = shader` and `material.user` (four vec4, `material_user[4]` in the shader) on a material, `r3d_shader_destroy` at the end (`r3d_shutdown` frees what is left). `examples_3d/custom_shader` is the template, `spatial/impostor/glue_karl2d/shaders` in odin_utilities has real ones.

- **GL and WebGL2** compile `source.glsl`, **D3D11** `source.hlsl`; a backend without text for its family (or the nil backend: it only counts) fails the creation with a log line. Write both, the formulas are the same.
- The backend puts the version header, `#define R3D_VERTEX` or `R3D_FRAGMENT`, and `r3d_common.glsl` in front of the GLSL (one text for both stages: `#ifdef R3D_VERTEX` / `#ifdef R3D_FRAGMENT`, each with its own `main`; `VARYING` and `FLAT_VARYING` declare what crosses; fragment output `layout(location = 0) out vec4`). The HLSL is compiled behind `r3d_common_d3d11.hlsl` and defines `vs_main(VS_IN)` and `ps_main`; its own `VS_OUT` struct is yours. HLSL reserved words (`point`) are not names, and `render3d_check` does not compile a custom shader of another project: run the demo.
- What the prelude gives: `Globals` (`view_proj`, `view`, `camera_position`, `time`, `viewport`, `sun_*`, ambient, fog, wind, the environment's `user[4]`), `Material` (`tint`, `flags` = albedo / vertex color / cutout / unlit, `pipeline_params` = double sided / blend / nearest, `material_user`, and the rest of the built-in fields), the texture units of the material (`albedo_tex` 1, `ramp_tex` 2, lights 3 to 5, `normal_tex` 6, `emissive_tex` 7, `occlusion_tex` 8, `metal_tex` 9, `shadow_map` 10; the material's textures are bound the same way, so an impostor atlas rides in `albedo` and `normal_map`; every material texture is seen by both stages on every backend, so a vertex shader may `texelFetch` / `Load` the albedo too, as gpu_particles reads its curve rows), the vertex attributes (`a_position`, `a_normal`, `a_uv`, `a_color`, ... / `VS_IN`) and the instance helpers. Instance texels 0 to 2 are the transform, 3 the tint, 4 and 5 the tween, 6 and 7 are free (`R3d_Instance.params[2]` and `[3]`). A shader that needs less sets `R3d_Shader_Source.instance_texels` (1 to 8, 0 = 8): the backend defines `INSTANCE_TEXELS` before the prelude, `INSTANCES_PER_ROW` follows (1024 / texels), and it is drawn with `r3d_draw_packed(mesh, material, data, count, texels)` from the caller's own struct of `texels * 16` bytes (`r3d_draw` and the built-in shader stay at 8; a draw of the wrong size is refused with a log line). Splats use 5 (80 bytes instead of 128).
- Fixed function state still follows the material (`double_sided`, `blend`, `nearest`), the instance data is the same one draw per mesh and material, and a custom shader draws the main pass only (no outline).
- Plain uniforms (GL and WebGL2): a GLSL shader may declare `uniform vec4 shader_uniforms[N];` and `r3d_shader_set_uniforms(shader, values)` writes `values` (at most N vec4) into it at once. They stay in the program until set again, and a draw runs when `r3d_draw*` is called, so a value set before a draw is the one it uses. Use them for what is the same over a whole draw and steers loops or branches: Mesa's radeonsi copies the values of plain uniforms into the program and compiles it again when they change (`InlineUniforms` in `AMD_DEBUG=ps,stats`), which values in `material_user` (a uniform block) or in flat varyings never get; a full screen pass of odin_utilities' ambient occlusion was 0.25 ms slower on a Steam Deck with its loop counts in flat varyings. D3D11 and the nil backend answer false (an HLSL shader keeps such values in instance texels or `material_user`), and so does a shader without the array.
- A user texture: `R3d_Material.user_texture` is bound at unit 11 (`user_tex`, `t11` in HLSL) on every backend, seen by both stages and sampled with the material's sampler; the built-in shader ignores it. It is for a texture a custom shader needs beside the material's own maps, such as a screen space term (odin_utilities' ambient occlusion reads it with `texelFetch` at the pixel and multiplies the part's `occlusion_map` with it).

## Blend modes

`R3d_Material.blend` turns blending on (depth tested, not written), `blend_mode` picks the factors: `.Alpha` (SRC_ALPHA, ONE_MINUS_SRC_ALPHA, the default), `.Premultiplied` (ONE, ONE_MINUS_SRC_ALPHA) and `.Additive` (SRC_ALPHA, ONE); the alpha of the target is kept in these three. `.Premultiplied_Coverage` blends colour as `.Premultiplied` and alpha with the same factors, so a layer cleared to 0 ends with its coverage in alpha (an offscreen layer laid over the picture later, as the half resolution particles of odin_utilities). The mode reaches the shaders as `pipeline_params.y` = 1, 2, 3, 4 (0: no blending). The built-in shader multiplies its colour by alpha in `.Premultiplied` and `.Premultiplied_Coverage`, so a built-in material looks the same in `.Alpha` and `.Premultiplied`; a custom shader writes premultiplied colour itself, which lets one draw both cover (alpha) and add light (alpha 0).

## Instance buffers

`r3d_draw` and `r3d_draw_packed` copy the drawn instances to the GPU on every draw. Instances that mostly stay the same (particles written once at spawn, static props) go into an `R3d_Instance_Buffer` instead: a float texture of the backend that lives as long as the buffer.

- `r3d_instance_buffer_create(capacity, instance_texels = 8)`: at most `R3D_INSTANCE_BUFFER_MAX_ROWS` (16384) texture rows, so `16384 * (1024 / instance_texels)` instances.
- `r3d_instance_buffer_update(buffer, first, data, count)` copies `count` instances to slot `first` (inside or outside a scene); the run is cut by `r3d_instance_pieces` into at most three texture pieces (the rest of the first row, whole rows, the start of the last row). Write only the slots that changed.
- `r3d_draw_buffer(mesh, material, buffer, count)` draws instances `0 ..< count` in one draw, nothing is copied. The shader's `instance_texels` has to be the buffer's, as for `r3d_draw_packed`.
- Backends: GL and WebGL2 `glTexSubImage2D` per piece, D3D11 a DEFAULT usage texture and `UpdateSubresource` per piece (a draw from a buffer binds its view at slot 0, a copying draw binds the layer's own one back), nil counts.

## Render textures

- A scene in a render texture lies as 2D drawing in the same texture does: the layer does not turn its projection (it did until 2026-12-25: on GL and WebGL 3D was upside down against 2D in the same texture, and the texture is marked `flip_y`, so `draw_texture` showed it upside down). GL keeps its own row order in the texture; Karl2D's draw turns it.
- `r3d_read_pixels` hands the rows top first on every backend, the screen and render textures alike (GL and WebGL turn the rows of a render texture), and reads an RGBA8 texture as bytes (WebGL2 cannot read it as floats); `r3d_read_pixels_into` reads the same into the caller's buffer without allocating (false and the size when the buffer is short). `r3d_read_pixels_float` hands the floats of an `.RGBA_32_Float` render texture as they are, same row order (false for the screen and RGBA8 textures): a depth or other data written into a float target, which the byte reader would cut to 1/255.
- `create_render_texture(width, height, mip_levels, format)` (ODIN_PLUG change): `.RGBA_32_Float` (default) or `.RGBA_8_Norm`.

## GPU timer

`r3d_timer_begin()` / `r3d_timer_end()` around draws inside a scene measure their GPU time; `r3d_timer_read()` answers the newest finished result in ms, without waiting (a few frames old). Inside a scene the layer sends each draw at once, so only the draws between the two calls are in it; outside a scene `r3d_timer_begin` answers false. One timer for the layer, a ring of `R3D_TIMER_QUERIES` (4): a begin is refused while the oldest query is unread, so read every frame.

- Backends: D3D11 a TIMESTAMP_DISJOINT query with two TIMESTAMPs, GL `GL_TIME_ELAPSED`, results read with `DONOTFLUSH` / `QUERY_RESULT_AVAILABLE`; WebGL and nil answer false.
- Measured with odin_utilities particles_gpu_3d: in an RGBA32F render texture (the default) blending large overlapping sprites cost about four times what raylib's RGBA8 target does (sixteen fires 1.8 to 2.7 ms against 0.3 to 0.6); with `create_render_texture(..., format = .RGBA_8_Norm)` 0.32 ms on D3D11, 0.46 on GL.

## Known facts about this branch

- `tools/api_verifier` already reports `karl2d.doc.odin` as out of date (the ODIN_PLUG commits added `get_internal_state` and `parent_window`); the 3D layer adds no lines to `karl2d.odin`.
- `odin check` of Linux targets needs the compiled stb libraries (`vendor/stb/src/build_stb.sh`), for upstream examples as well.

## Rebasing

```
cd karl2d
git fetch upstream
git rebase upstream/master          # one branch: the ODIN_PLUG commits come first, the RENDER3D commits after them
odin check examples_3d/toon_scene -vet -strict-style
odin test tests/render3d -define:KARL2D_RENDER_BACKEND=nil -define:KARL2D_AUDIO_BACKEND=nil
```
Run `odin run tools/render3d_check` after a rebase (odin_plug runs it for you with `odin run tools/dev -- karl2d`). Compile errors after a rebase are expected only in `render3d_internal.odin` and the `render3d_backend_*.odin` files.
