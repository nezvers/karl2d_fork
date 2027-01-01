# karl2d for odin_plug

The branch `render3d` of https://github.com/nezvers/karl2d_fork (the only branch besides `master`) is upstream Karl2D
(https://github.com/karl-zylinski/karl2d) plus the changes audio plugin editors need (the `ODIN_PLUG:` commits, listed here)
and the 3D layer on top of them (the `RENDER3D:` commits, see `RENDER3D.md`). Every change is its own commit
and every changed line is marked with `// ODIN_PLUG:` so rebasing on upstream stays easy.

Upstream base: `2d3e1cd` (Update README.md)

## Changes

| Commit | Files | What and why |
|---|---|---|
| embed into a parent window | `karl2d.odin` (`Init_Options.parent_window`), `platform_windows.odin` (`windows_init_embedded`, `windows_embedded_class_name`, `Windows_State.embedded/parent`, `windows_set_screen_size`, `windows_set_window_mode`, `WM_DESTROY`), `platform_bindings/windows/win32_extra` (`GetModuleHandleExW`) | Plugin editors are child windows inside the host's window. The window class is registered per DLL under a unique name and unregistered when the editor closes (two plugins built with Karl2D would otherwise share one window procedure). DPI awareness and `PostQuitMessage` are process wide and belong to the host. Window modes do not apply to a child window. |
| embed into a parent window (Linux, X11) | `platform_linux.odin`, `platform_linux_window_x11.odin` (`embedded`), `platform_linux_embed.odin` (`Gl_Binding`, `get_gl_binding`, `set_gl_binding`, `make_window_current`, `get_native_window`, `get_native_window_size`), `platform_bindings/linux/x11` (`ReparentWindow`, `SetInputFocus`), `platform_bindings/linux/glx` (`GetCurrentContext/Drawable/Display`) | `parent_window` is the X11 window id. X11 is forced for embedded windows (hosts hand out X11 ids, Wayland sessions use XWayland), gamepads are left to the host, and scaling, size hints and window manager protocols do not apply to a child. The window takes the keyboard focus when clicked. The host's thread may have a GL context of its own, so an editor saves it, makes its own current and puts it back. |
| allow several instances | `karl2d.odin` (`init`, `get_internal_state`) | A host opens one editor per plugin instance. `init` makes the new `State` current instead of asserting; editors switch with `set_internal_state` before drawing and can restore with `get_internal_state`. Only `s` and `frame_allocator` are package globals, `set_internal_state` already swaps both. |
| per vertex colors | `karl2d.odin` (`Colored_Vertex`, `draw_colored_triangles`) | Triangles with a color per vertex for gradients (meters, spectra) in one batch; the batch is split in chunks so a long list never overflows it. |
| render texture format | `karl2d.odin` (`create_render_texture` takes `format`), `render_backend_interface.odin`, `render_backend_d3d11.odin`, `render_backend_gl.odin`, `render_backend_webgl.odin`, `render_backend_nil.odin` (`create_render_texture`), `karl2d.doc.odin` | Every render texture was RGBA32F. A picture needs 8 bits a channel, and blending large sprites into a float target cost four times as much (particles: 1.8 to 2.7 ms of GPU time against 0.32). `.RGBA_32_Float` stays the default. Since 2026-12-27 also R and RG in 32 bit float and 8 bit (`RENDER_TEXTURE_FORMATS`; GL takes the format's own internal format, half floats where GLES renders only to those): single channel depth for ambient occlusion. Since 2026-12-28 also `.RGBA_16_Float` (last in `Pixel_Format`, so upstream values stay): a scene target for tone mapping at half the bytes (a Steam Deck spent 0.35 ms a frame more on RGBA32F), and WebGL 2 blends into it with EXT_color_buffer_float alone (float32 also needs EXT_float_blend). |
| multisampled render textures | `karl2d.odin` (`create_render_texture` takes `samples`, `resolve_render_texture`), `render_backend_interface.odin` (`resolve_render_target`), `render_backend_d3d11.odin` (a multisampled texture behind the render target view, `ResolveSubresource`), `render_backend_gl.odin`, `render_backend_webgl.odin` (multisampled colour and depth renderbuffers in the draw framebuffer, the texture in a resolve framebuffer, `BlitFramebuffer`), `render_backend_nil.odin`, `render3d_types.odin` (`R3d_Material.alpha_to_coverage`), `render3d.odin`, `render3d_backend_d3d11.odin`, `render3d_backend_gl.odin`, `render3d_backend_webgl.odin`, `karl2d.doc.odin` | The official Box3D renderer draws its scene into a 4x multisampled half float target and resolves it before the tone map; its ray traced spheres and capsules write their silhouette coverage as alpha to coverage. A render texture with `samples` > 1 keeps the multisampled buffers in the fields the layer already draws into, so drawing is unchanged; its `texture` is the single sampled resolve target. Reading pixels of a multisampled target in the GL backends is refused (resolve, then read the texture). |
| opacity groups | `karl2d.odin` (`begin_opacity_group`, `end_opacity_group`, `Opacity_Group`), `render_backend_interface.odin` (`create_copy_texture`, `copy_target`), `render_backend_d3d11.odin` (`CopySubresourceRegion`, a multisampled source is resolved first), `render_backend_gl.odin`, `render_backend_webgl.odin` (`glCopyTexSubImage2D`), `render_backend_nil.odin`, `karl2d.doc.odin` | A container of a ui that fades has to fade as one picture, as `opacity` of CSS. What is on the target is copied before the group and drawn over it at the end with what is missing of the opacity, which gives the same colors as a group that is blended by itself, but needs no target with a right alpha channel and leaves text, clips and multisampling as they are. |
| depth only draws | `render3d_types.odin` (`R3d_Material.depth_only`), `render3d.odin` (`pipeline.w` 2), `render3d_backend_d3d11.odin` (a blend state with `RenderTargetWriteMask` 0), `render3d_backend_gl.odin`, `render3d_backend_webgl.odin` (`ColorMask` off for the draw) | A depth prepass into the multisampled scene target before the shapes are shaded, so the shading pass runs once per visible sample (box3d: 0.32 to 0.41 ms less on a Steam Deck). An opaque material only; `pipeline.w` 1 stays alpha to coverage. |
| coverage blend | `render3d_types.odin` (`R3d_Blend_Mode.Premultiplied_Coverage`), `render3d_backend_d3d11.odin` (alpha factors per mode), `render3d_backend_gl.odin`, `render3d_backend_webgl.odin`, `render3d_shaders/r3d_mesh.glsl`, `r3d_mesh_d3d11.hlsl`, `RENDER3D.md` | The other modes keep the target's alpha, so an offscreen layer (half resolution particles, drawn into a target cleared to 0 and laid over the picture) never learnt what it covers. The new mode, last in the enum (`pipeline_params.y` 4), blends alpha with the colour's premultiplied factors. |
| pump only own messages | `platform_windows.odin` (`windows_get_events`) | The host runs the message loop of the UI thread. Embedded windows peek only their own messages, otherwise Karl2D would dispatch the host's messages. |

Not code changes, how odin_plug uses Karl2D:
- Host driven frames: Karl2D never owns a loop, the editor calls `update()`/`present()` from a host timer
  (Windows: `WM_TIMER`; Linux has no message loop in a plugin: CLAP `timer-support`, VST3 `IRunLoop`). Use `Init_Options.disable_vsync = true` for embedded editors,
  vsync would make every open editor wait for the display in turn.
- No audio: build plugins with `-define:KARL2D_AUDIO_BACKEND=nil`, the plugin host owns audio.
- Not done yet: macOS embedding (NSView child), it ignores `parent_window` for now.

## Rebasing on upstream

```
cd karl2d
git fetch upstream
git rebase upstream/master          # conflicts only appear in lines marked // ODIN_PLUG:
odin check examples/basics -vet
odin run tools/render3d_check
git push --force-with-lease origin render3d
cd ..
git add karl2d                      # odin_plug records the new submodule commit
```
Update "Upstream base" above after a rebase. Keep `master` of the fork equal to upstream (`git push origin upstream/master:master`).
