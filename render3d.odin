// RENDER3D: public API of the stylized 3D forward renderer. New file, it only reads karl2d through get_internal_state() (see render3d_internal.odin and RENDER3D.md).
package karl2d

import hm "core:container/handle_map"
import "base:runtime"
import "core:log"
import "core:math/linalg"

R3d_Stats :: struct {
	passes: int,
	draw_calls: int,
	instances: int,
	triangles: int,
}

R3d_State :: struct {
	allocator: runtime.Allocator,
	backend: R3d_Backend_Interface,
	backend_state: ^R3d_Backend_State,
	meshes: hm.Dynamic_Handle_Map(R3d_Mesh_Object, R3d_Mesh),
	shaders: hm.Dynamic_Handle_Map(R3d_Shader_Object, R3d_Shader),
	instance_buffers: hm.Dynamic_Handle_Map(R3d_Instance_Buffer_Object, R3d_Instance_Buffer),
	max_instances: int,
	in_scene: bool,
	timing: bool,
	stats: R3d_Stats,
	frustum: R3d_Frustum,
	light_textures: ^R3d_Light_Textures,
	light_stats: R3d_Light_Stats,
	in_shadow: bool,
	shadow_ready: bool,
	shadow_view_projs: [R3D_SHADOW_CASCADES_MAX]Mat4,
	shadow_globals: [R3D_SHADOW_CASCADES_MAX]R3d_Globals,
	shadow_count: int,
	shadow_cascade: int,
	shadow_size: int,
	shadow_info: [4]f32,
	shadow_params: [4]f32,
	shadow_splits: [4]f32,
	shadow_texels: [4]f32,
	shadow_biases: [4]f32,
	shadow_kernel: [4]f32,
	scene_globals: R3d_Globals,
}

@(private="file")
r3d: ^R3d_State

r3d_init :: proc(max_instances := R3D_DEFAULT_MAX_INSTANCES, allocator := context.allocator) -> bool {
	assert(r3d == nil, "r3d_init called twice")
	ks := r3d_karl2d_state()

	if !ks.depth_test {
		log.error("r3d_init needs Init_Options.depth_test = true, the 3D layer shares the depth buffer of karl2d")
		return false
	}

	if !R3D_BACKEND_AVAILABLE {
		log.warnf("The 3D layer has no implementation for the '%v' render backend yet, 3D draws are ignored", RENDER_BACKEND_NAME)
	}

	r3d = new(R3d_State, allocator)
	r3d.allocator = allocator
	r3d.backend = R3D_BACKEND
	r3d.max_instances = max(max_instances, R3D_INSTANCES_PER_ROW)
	r3d.light_textures = new(R3d_Light_Textures, allocator)
	hm.dynamic_init(&r3d.meshes, allocator)
	hm.dynamic_init(&r3d.shaders, allocator)
	hm.dynamic_init(&r3d.instance_buffers, allocator)

	backend_state, state_err := mem_alloc_state(r3d.backend.state_type, allocator)

	if state_err != nil {
		log.errorf("Could not allocate the 3D backend state: %v", state_err)
		free(r3d, allocator)
		r3d = nil
		return false
	}

	r3d.backend_state = (^R3d_Backend_State)(backend_state)

	if !r3d.backend.init(r3d.backend_state, ks.rb_state, r3d.max_instances, allocator) {
		log.error("The 3D backend failed to initialize")
		free(backend_state, allocator)
		hm.dynamic_destroy(&r3d.meshes)
		hm.dynamic_destroy(&r3d.shaders)
		hm.dynamic_destroy(&r3d.instance_buffers)
		free(r3d, allocator)
		r3d = nil
		return false
	}

	return true
}

r3d_shutdown :: proc() {
	if r3d == nil {
		return
	}

	for mesh_iter := hm.iterator_make(&r3d.meshes); mesh, _ in hm.iterate(&mesh_iter) {
		r3d.backend.destroy_mesh(r3d.backend_state, mesh.native)
	}

	for shader_iter := hm.iterator_make(&r3d.shaders); shader, _ in hm.iterate(&shader_iter) {
		r3d.backend.destroy_shader(r3d.backend_state, shader.native)
	}

	for buffer_iter := hm.iterator_make(&r3d.instance_buffers); buffer, _ in hm.iterate(&buffer_iter) {
		r3d.backend.destroy_instance_buffer(r3d.backend_state, buffer.native)
	}

	r3d.backend.shutdown(r3d.backend_state)
	free(r3d.backend_state, r3d.allocator)
	hm.dynamic_destroy(&r3d.meshes)
	hm.dynamic_destroy(&r3d.shaders)
	hm.dynamic_destroy(&r3d.instance_buffers)
	allocator := r3d.allocator
	free(r3d.light_textures, allocator)
	free(r3d, allocator)
	r3d = nil
}

r3d_mesh_create :: proc(vertices: []R3d_Vertex, indices: []u32) -> (R3d_Mesh, bool) {
	if len(vertices) == 0 || len(indices) == 0 || len(indices) % 3 != 0 {
		log.error("r3d_mesh_create needs vertices and a whole number of triangles")
		return R3D_MESH_NONE, false
	}

	native, ok := r3d.backend.create_mesh(r3d.backend_state, vertices, indices)

	if !ok {
		return R3D_MESH_NONE, false
	}

	handle, add_err := hm.add(&r3d.meshes, R3d_Mesh_Object{native = native})

	if add_err != nil {
		log.errorf("Failed creating mesh. Error: %v", add_err)
		r3d.backend.destroy_mesh(r3d.backend_state, native)
		return R3D_MESH_NONE, false
	}

	return handle, true
}

r3d_mesh_update_vertices :: proc(mesh: R3d_Mesh, first: int, vertices: []R3d_Vertex) -> bool {
	object := hm.get(&r3d.meshes, mesh)

	if object == nil || first < 0 || first + len(vertices) > object.native.vertex_count {
		return false
	}

	if len(vertices) > 0 {
		r3d.backend.update_mesh_vertices(r3d.backend_state, object.native, first, vertices)
	}

	return true
}

r3d_mesh_create_from_data :: proc(data: R3d_Mesh_Data) -> (R3d_Mesh, bool) {
	return r3d_mesh_create(data.vertices[:], data.indices[:])
}

r3d_mesh_destroy :: proc(mesh: R3d_Mesh) {
	if object := hm.get(&r3d.meshes, mesh); object != nil {
		r3d.backend.destroy_mesh(r3d.backend_state, object.native)
		hm.remove(&r3d.meshes, mesh)
	}
}

// Builds a custom shader (see `R3d_Shader_Source` and RENDER3D.md). Call it after `r3d_init`; false when the source of this backend's family is missing or does not compile.
r3d_shader_create :: proc(source: R3d_Shader_Source) -> (R3d_Shader, bool) {
	if source.instance_texels < 0 || source.instance_texels > R3D_INSTANCE_TEXELS {
		log.warnf("R3d_Shader_Source.instance_texels is %v, it has to be 0 to %v", source.instance_texels, R3D_INSTANCE_TEXELS)
		return {}, false
	}

	native, ok := r3d.backend.create_shader(r3d.backend_state, source)

	if !ok {
		return {}, false
	}

	handle, add_err := hm.add(&r3d.shaders, R3d_Shader_Object{native = native})

	if add_err != nil {
		log.errorf("Failed creating shader. Error: %v", add_err)
		r3d.backend.destroy_shader(r3d.backend_state, native)
		return {}, false
	}

	return handle, true
}

r3d_shader_set_uniforms :: proc(shader: R3d_Shader, values: [][4]f32) -> bool {
	object := hm.get(&r3d.shaders, shader)

	if object == nil || len(values) == 0 {
		return false
	}

	return r3d.backend.set_shader_uniforms(r3d.backend_state, object.native, values)
}

r3d_shader_destroy :: proc(shader: R3d_Shader) {
	if object := hm.get(&r3d.shaders, shader); object != nil {
		r3d.backend.destroy_shader(r3d.backend_state, object.native)
		hm.remove(&r3d.shaders, shader)
	}
}

r3d_instance_buffer_create :: proc(capacity: int, instance_texels := R3D_INSTANCE_TEXELS) -> (R3d_Instance_Buffer, bool) {
	if instance_texels < 1 || instance_texels > R3D_INSTANCE_TEXELS {
		log.warnf("r3d_instance_buffer_create: instance_texels is %v, it has to be 1 to %v", instance_texels, R3D_INSTANCE_TEXELS)
		return {}, false
	}

	per_row := R3D_INSTANCE_ROW_TEXELS / instance_texels
	rows := (capacity + per_row - 1) / per_row

	if capacity < 1 || rows > R3D_INSTANCE_BUFFER_MAX_ROWS {
		log.warnf("r3d_instance_buffer_create: a capacity of %v instances of %v texels does not fit, at most %v", capacity, instance_texels, R3D_INSTANCE_BUFFER_MAX_ROWS * per_row)
		return {}, false
	}

	native, ok := r3d.backend.create_instance_buffer(r3d.backend_state, capacity, instance_texels)

	if !ok {
		return {}, false
	}

	handle, add_err := hm.add(&r3d.instance_buffers, R3d_Instance_Buffer_Object{native = native})

	if add_err != nil {
		log.errorf("Failed creating instance buffer. Error: %v", add_err)
		r3d.backend.destroy_instance_buffer(r3d.backend_state, native)
		return {}, false
	}

	return handle, true
}

r3d_instance_buffer_update :: proc(buffer: R3d_Instance_Buffer, first: int, data: rawptr, count: int) {
	object := hm.get(&r3d.instance_buffers, buffer)

	if object == nil || count <= 0 {
		return
	}

	assert(first >= 0 && first + count <= object.native.capacity, "r3d_instance_buffer_update past the capacity of the buffer")

	if !r3d.in_scene {
		draw_current_batch()
	}

	r3d.backend.update_instance_buffer(r3d.backend_state, object.native, first, data, count)

	if !r3d.in_scene {
		r3d_karl2d_state().draw_call_changes = DRAW_CALL_CHANGE_ALL
	}
}

r3d_instance_buffer_destroy :: proc(buffer: R3d_Instance_Buffer) {
	if object := hm.get(&r3d.instance_buffers, buffer); object != nil {
		r3d.backend.destroy_instance_buffer(r3d.backend_state, object.native)
		hm.remove(&r3d.instance_buffers, buffer)
	}
}

r3d_timer_begin :: proc() -> bool {
	if !r3d.in_scene || r3d.timing {
		return false
	}

	r3d.timing = r3d.backend.timer_begin(r3d.backend_state)
	return r3d.timing
}

r3d_timer_end :: proc() {
	if !r3d.timing {
		return
	}

	r3d.backend.timer_end(r3d.backend_state)
	r3d.timing = false
}

r3d_timer_read :: proc() -> (ms: f32, ok: bool) {
	return r3d.backend.timer_poll(r3d.backend_state)
}

r3d_stats :: proc() -> R3d_Stats {
	return r3d.stats
}

r3d_reset_stats :: proc() {
	r3d.stats = {}
}

r3d_shadow_begin :: proc(camera: R3d_Camera, environment: R3d_Environment) -> bool {
	assert(!r3d.in_scene, "r3d_shadow_begin inside a scene")
	r3d.shadow_ready = false

	if environment.shadow.mode == .Off || linalg.length2(environment.sun_direction) < 1e-8 {
		return false
	}

	ks := r3d_karl2d_state()
	draw_current_batch()
	width, height: int

	if ks.current_render_target == RENDER_TARGET_NONE {
		width, height = get_screen_width(), get_screen_height()
	} else {
		width, height = ks.current_render_target_width, ks.current_render_target_height
	}

	fits, count := r3d_shadow_fit_cascades(camera, f32(width) / f32(max(height, 1)), environment.sun_direction, environment.shadow)
	_, size, strength, _ := r3d_shadow_settings(environment.shadow)
	clip_min, clip_max := ks.rb.get_depth_clip_range()
	r3d.shadow_splits, r3d.shadow_texels, r3d.shadow_biases = {}, {}, {}

	for i in 0 ..< count {
		fit := fits[i]
		view, projection := r3d_camera_matrices(fit.camera, 1, clip_min, clip_max)
		r3d.shadow_globals[i] = r3d_make_globals(fit.camera, environment, view, projection, fit.size, fit.size)
		r3d.shadow_view_projs[i] = r3d.shadow_globals[i].view_proj
		r3d.shadow_splits[i] = fit.distance
		r3d.shadow_texels[i] = fit.texel_world
		r3d.shadow_biases[i] = R3D_SHADOW_BIAS_TEXELS * fit.texel_world / fit.depth_range
	}

	if !r3d.backend.begin_shadow_pass(r3d.backend_state, size, &r3d.shadow_globals[0]) {
		return false
	}

	last := fits[count - 1]
	r3d.shadow_count = count
	r3d.shadow_size = size
	r3d.shadow_info = {f32(count), 1 / f32(size), 0.5 if count > 1 else 1, strength}
	r3d.shadow_kernel = {1 if environment.shadow.soft else 0, 0, 0, 0}
	r3d.shadow_params = {clip_min, clip_max, last.reach - (last.reach - (fits[count - 2].distance if count > 1 else 0)) * R3D_SHADOW_FADE, last.reach}
	r3d.in_scene = true
	r3d.in_shadow = true
	r3d.stats.passes += 1
	r3d_shadow_cascade(0)
	return true
}

r3d_shadow_cascades :: proc() -> int {
	return r3d.shadow_count if r3d.in_shadow else 0
}

r3d_shadow_cascade :: proc(index: int) {
	assert(r3d.in_shadow && index >= 0 && index < r3d.shadow_count, "r3d_shadow_cascade outside r3d_shadow_begin / r3d_shadow_end or past r3d_shadow_cascades()")
	quadrant := r3d.shadow_size / 2 if r3d.shadow_count > 1 else r3d.shadow_size
	r3d.shadow_cascade = index
	r3d.backend.shadow_viewport(r3d.backend_state, (index % 2) * quadrant, (index / 2) * quadrant, quadrant, &r3d.shadow_globals[index])
}

r3d_shadow_end :: proc() {
	assert(r3d.in_shadow, "r3d_shadow_end without r3d_shadow_begin")
	r3d.backend.end_shadow_pass(r3d.backend_state)
	r3d.in_scene = false
	r3d.in_shadow = false
	r3d.shadow_ready = true
	r3d_karl2d_state().draw_call_changes = DRAW_CALL_CHANGE_ALL
}

r3d_begin_scene :: proc(camera: R3d_Camera, environment: R3d_Environment, lights: []R3d_Light = nil) {
	assert(!r3d.in_scene, "r3d_begin_scene called twice without r3d_end_scene")
	ks := r3d_karl2d_state()

	draw_current_batch()

	target := ks.current_render_target
	width, height: int

	if target == RENDER_TARGET_NONE {
		width, height = get_screen_width(), get_screen_height()
	} else {
		width, height = ks.current_render_target_width, ks.current_render_target_height
	}

	clip_min, clip_max := ks.rb.get_depth_clip_range()
	view, projection := r3d_camera_matrices(camera, f32(width) / f32(max(height, 1)), clip_min, clip_max)
	globals := r3d_make_globals(camera, environment, view, projection, width, height)
	r3d.frustum = r3d_frustum_from_view_projection(globals.view_proj, camera.position)
	r3d.light_stats = {}

	if r3d.shadow_ready && environment.shadow.mode != .Off {
		globals.sun_shadow_matrices = r3d.shadow_view_projs
		globals.sun_shadow_info = r3d.shadow_info
		globals.sun_shadow_params = r3d.shadow_params
		globals.sun_shadow_splits = r3d.shadow_splits
		globals.sun_shadow_texels = r3d.shadow_texels
		globals.sun_shadow_biases = r3d.shadow_biases
		globals.sun_shadow_kernel = r3d.shadow_kernel
	}

	if len(lights) > 0 {
		near := camera.near if camera.near > 0 else 0.1
		far := camera.far if camera.far > near else 200
		params := r3d_cluster_params(near, far)
		r3d.light_stats = r3d_bin_lights(r3d.light_textures, lights, view, globals.view_proj, params)
		globals.lights = {f32(r3d.light_stats.lights), R3D_CLUSTERS_X, R3D_CLUSTERS_Y, R3D_CLUSTERS_Z}
		globals.cluster = {params.near, params.far, params.scale, params.bias}
		r3d.backend.upload_lights(r3d.backend_state, r3d.light_textures)
	}

	r3d.scene_globals = globals
	r3d.backend.begin_pass(r3d.backend_state, target, width, height, &globals)
	r3d.in_scene = true
	r3d.stats.passes += 1
}

r3d_light_stats :: proc() -> R3d_Light_Stats {
	return r3d.light_stats
}

r3d_scene_frustum :: proc() -> R3d_Frustum {
	return r3d.frustum
}

r3d_end_scene :: proc() {
	assert(r3d.in_scene && !r3d.in_shadow, "r3d_end_scene without r3d_begin_scene")
	r3d.backend.end_pass(r3d.backend_state)
	r3d.in_scene = false
	r3d.shadow_ready = false
	r3d_karl2d_state().draw_call_changes = DRAW_CALL_CHANGE_ALL
}

r3d_draw :: proc(mesh: R3d_Mesh, material: R3d_Material, instances: []R3d_Instance) {
	r3d_draw_data(mesh, material, raw_data(instances), len(instances), R3D_INSTANCE_TEXELS)
}

r3d_draw_buffer :: proc(mesh: R3d_Mesh, material: R3d_Material, buffer: R3d_Instance_Buffer, count: int) {
	object := hm.get(&r3d.instance_buffers, buffer)

	if object == nil {
		return
	}

	r3d_draw_data(mesh, material, nil, min(count, object.native.capacity), object.native.instance_texels, object.native)
}

// `r3d_draw` for a custom shader made with `R3d_Shader_Source.instance_texels` below 8: `data` holds `count` instances of `instance_texels` * 16 bytes each (the caller's own
// struct, the layout is the shader's business). A material without that shader, or with one of another size, draws nothing.
r3d_draw_packed :: proc(mesh: R3d_Mesh, material: R3d_Material, data: rawptr, count: int, instance_texels: int) {
	r3d_draw_data(mesh, material, data, count, instance_texels)
}

r3d_draw_data :: proc(mesh: R3d_Mesh, material: R3d_Material, data: rawptr, total: int, instance_texels: int, buffer: R3d_Backend_Instance_Buffer = {}) {
	assert(r3d.in_scene, "r3d_draw outside r3d_begin_scene / r3d_end_scene")
	object := hm.get(&r3d.meshes, mesh)

	if object == nil || total == 0 || (r3d.in_shadow && material.blend) {
		return
	}

	pass := R3d_Pass.Shadow if r3d.in_shadow else .Main
	outline := material.outline_width > 0 && material.shader == {} && !r3d.in_shadow
	ks := r3d_karl2d_state()
	constants := r3d_make_material_constants(material)
	shader: R3d_Backend_Shader

	if material.shader != {} {
		custom := hm.get(&r3d.shaders, material.shader)

		if custom == nil {
			return
		}

		shader = custom.native
	}

	shader_texels := shader.instance_texels if shader.instance_texels != 0 else R3D_INSTANCE_TEXELS

	if shader_texels != instance_texels {
		log.warnf("r3d_draw: instances of %v texels given to a shader that takes %v", instance_texels, shader_texels)
		return
	}

	albedo, ramp: Render_Backend_Texture
	maps: R3d_Backend_Maps

	if tex := hm.get(&ks.textures, material.albedo); tex != nil {
		albedo = tex.rb_texture
	}

	if tex := hm.get(&ks.textures, material.ramp); tex != nil {
		ramp = tex.rb_texture
	}

	if tex := hm.get(&ks.textures, material.normal_map); tex != nil {
		maps.normal = tex.rb_texture
	}

	if tex := hm.get(&ks.textures, material.emissive_map); tex != nil {
		maps.emissive = tex.rb_texture
	}

	if tex := hm.get(&ks.textures, material.occlusion_map); tex != nil {
		maps.occlusion = tex.rb_texture
	}

	if tex := hm.get(&ks.textures, material.metal_map); tex != nil {
		maps.metal = tex.rb_texture
	}

	if tex := hm.get(&ks.textures, material.user_texture); tex != nil {
		maps.user = tex.rb_texture
	}

	stride := instance_texels * 16
	done := 0

	if buffer.capacity > 0 {
		r3d.backend.draw(r3d.backend_state, object.native, pass, shader, &constants, albedo, ramp, maps, nil, total, buffer)
		r3d.stats.draw_calls += 1
		r3d.stats.instances += total
		r3d.stats.triangles += object.native.index_count / 3 * total

		if outline {
			r3d.backend.draw(r3d.backend_state, object.native, .Outline, {}, &constants, albedo, ramp, maps, nil, total, buffer)
			r3d.stats.draw_calls += 1
		}

		return
	}

	for done < total {
		count := min(total - done, r3d.max_instances)
		chunk := rawptr(uintptr(data) + uintptr(done * stride))
		done += count

		r3d.backend.draw(r3d.backend_state, object.native, pass, shader, &constants, albedo, ramp, maps, chunk, count, {})
		r3d.stats.draw_calls += 1
		r3d.stats.instances += count
		r3d.stats.triangles += object.native.index_count / 3 * count

		if outline {
			r3d.backend.draw(r3d.backend_state, object.native, .Outline, {}, &constants, albedo, ramp, maps, chunk, count, {})
			r3d.stats.draw_calls += 1
		}
	}
}

r3d_draw_one :: proc(mesh: R3d_Mesh, material: R3d_Material, transform: Mat4, tint: [4]f32 = {1, 1, 1, 1}) {
	instance := r3d_instance_from_matrix(transform, tint)
	r3d_draw(mesh, material, {instance})
}

r3d_read_pixels :: proc(target: Render_Texture, allocator := context.allocator) -> (pixels: []u8, width: int, height: int, ok: bool) {
	width, height, _ = r3d_read_pixels_into(target, nil)

	if width == 0 || height == 0 {
		return nil, 0, 0, false
	}

	pixels = make([]u8, width * height * 4, allocator)
	_, _, ok = r3d_read_pixels_into(target, pixels)

	if !ok {
		delete(pixels, allocator)
		return nil, 0, 0, false
	}

	return pixels, width, height, true
}

r3d_read_pixels_into :: proc(target: Render_Texture, pixels: []u8) -> (width: int, height: int, ok: bool) {
	ks := r3d_karl2d_state()
	draw_current_batch()

	format := Pixel_Format.RGBA_8_Norm

	if target.render_target == RENDER_TARGET_NONE {
		width, height = get_screen_width(), get_screen_height()
	} else {
		tex := hm.get(&ks.textures, target.texture)

		if tex == nil {
			return 0, 0, false
		}

		width, height, format = tex.width, tex.height, tex.format
	}

	if len(pixels) < width * height * 4 {
		return width, height, false
	}

	ok = r3d.backend.read_pixels(r3d.backend_state, target.render_target, width, height, format, pixels[:width * height * 4], nil)
	return width, height, ok
}

r3d_read_pixels_float :: proc(target: Render_Texture, allocator := context.allocator) -> (pixels: []f32, width: int, height: int, ok: bool) {
	ks := r3d_karl2d_state()
	draw_current_batch()
	tex := hm.get(&ks.textures, target.texture)

	if target.render_target == RENDER_TARGET_NONE || tex == nil || tex.format != .RGBA_32_Float {
		return nil, 0, 0, false
	}

	width, height = tex.width, tex.height
	pixels = make([]f32, width * height * 4, allocator)
	ok = r3d.backend.read_pixels(r3d.backend_state, target.render_target, width, height, tex.format, nil, pixels)

	if !ok {
		delete(pixels, allocator)
		return nil, 0, 0, false
	}

	return pixels, width, height, true
}

r3d_scene_globals :: proc() -> R3d_Globals {
	return r3d.scene_globals
}

@(private="file")
r3d_make_globals :: proc(camera: R3d_Camera, env: R3d_Environment, view, projection: Mat4, width, height: int) -> R3d_Globals {
	g: R3d_Globals
	g.view = view
	g.view_proj = projection * view
	g.camera_position = {camera.position.x, camera.position.y, camera.position.z, 1}
	g.time = {f32(get_time()), get_frame_time(), 0, 0}

	if time, ok := env.time_override.?; ok {
		g.time.x = time
	}
	g.viewport = {f32(width), f32(height), 1 / f32(max(width, 1)), 1 / f32(max(height, 1))}

	sun := env.sun_direction
	if linalg.length2(sun) > 1e-8 {
		sun = linalg.normalize(sun)
	}

	g.sun_direction = {sun.x, sun.y, sun.z, 0}
	g.sun_color = {env.sun_color.x, env.sun_color.y, env.sun_color.z, 1}
	g.ambient_sky = {env.ambient_sky.x, env.ambient_sky.y, env.ambient_sky.z, 1}
	g.ambient_ground = {env.ambient_ground.x, env.ambient_ground.y, env.ambient_ground.z, 1}
	g.fog_color = {env.fog_color.x, env.fog_color.y, env.fog_color.z, 1}
	g.fog_params = {env.fog_density, env.fog_start, env.fog_height_falloff, 0}

	wind := env.wind_direction
	if linalg.length2(wind) > 1e-8 {
		wind = linalg.normalize(wind) * env.wind_strength
	}

	g.wind = {wind.x, wind.y, wind.z, env.wind_frequency}
	g.wind_params = {env.wind_gust, 0, 0, 0}
	g.user = env.user
	return g
}

@(private="file")
r3d_make_material_constants :: proc(m: R3d_Material) -> R3d_Material_Constants {
	c: R3d_Material_Constants
	c.tint = m.tint
	c.toon = {m.toon_bands, m.toon_softness, m.toon_ramp_mix, m.shade_floor}
	c.rim_color = {m.rim_color.x, m.rim_color.y, m.rim_color.z, m.rim_power}
	c.rim_params = {m.rim_threshold, m.rim_softness, 0, 0}
	c.specular = {m.specular_color.x, m.specular_color.y, m.specular_color.z, m.specular_power}
	c.outline_color = m.outline_color
	c.outline_params = {m.outline_width, 0, 0, 0}
	c.flags = {
		1 if m.albedo != TEXTURE_NONE else 0,
		1 if m.use_vertex_color else 0,
		m.cutout,
		1 if m.unlit else 0,
	}
	c.wind = {m.wind_weight, max(m.wind_height, 0.001), 0, 0}
	if m.normal_map != TEXTURE_NONE {
		c.normal = {1, m.normal_scale if m.normal_scale > 0 else 1, 0, 0}
	}
	has_emissive_map := (m.emissive_map != TEXTURE_NONE)
	c.emissive = {m.emissive.x, m.emissive.y, m.emissive.z, 1 if has_emissive_map else 0}
	has_occlusion_map := (m.occlusion_map != TEXTURE_NONE)
	c.surface.x = (m.occlusion_strength if m.occlusion_strength > 0 else 1) if has_occlusion_map else 0
	if m.metal {
		c.surface.y = 2 if (m.metal_map != TEXTURE_NONE) else 1
		c.surface.z = m.metallic
		c.surface.w = m.roughness
	}
	c.pipeline = {1 if m.double_sided else 0, f32(int(m.blend_mode) + 1) if m.blend else 0, 1 if m.nearest else 0, 3 if m.depth_always && !m.blend else 2 if m.depth_only && !m.blend else 1 if m.alpha_to_coverage && !m.blend else 0}
	c.user = m.user
	return c
}

@(private="file")
mem_alloc_state :: proc(type: typeid, allocator: runtime.Allocator) -> (rawptr, runtime.Allocator_Error) {
	ti := type_info_of(type)
	memory, err := runtime.mem_alloc(ti.size, ti.align, allocator)
	return raw_data(memory), err
}
