// RENDER3D: 3D backend that draws nothing and counts what it was asked to draw, for tests and for backends without a 3D implementation.
#+private package
package karl2d

import "base:runtime"

R3D_BACKEND_NIL :: R3d_Backend_Interface {
	state_type = R3d_Nil_State,
	init = r3d_nil_init,
	shutdown = r3d_nil_shutdown,
	create_mesh = r3d_nil_create_mesh,
	destroy_mesh = r3d_nil_destroy_mesh,
	update_mesh_vertices = r3d_nil_update_mesh_vertices,
	create_shader = r3d_nil_create_shader,
	destroy_shader = r3d_nil_destroy_shader,
	set_shader_uniforms = r3d_nil_set_shader_uniforms,
	create_instance_buffer = r3d_nil_create_instance_buffer,
	update_instance_buffer = r3d_nil_update_instance_buffer,
	destroy_instance_buffer = r3d_nil_destroy_instance_buffer,
	upload_lights = r3d_nil_upload_lights,
	begin_pass = r3d_nil_begin_pass,
	end_pass = r3d_nil_end_pass,
	begin_shadow_pass = r3d_nil_begin_shadow_pass,
	end_shadow_pass = r3d_nil_end_shadow_pass,
	shadow_viewport = r3d_nil_shadow_viewport,
	draw = r3d_nil_draw,
	read_pixels = r3d_nil_read_pixels,
	timer_begin = r3d_nil_timer_begin,
	timer_end = r3d_nil_timer_end,
	timer_poll = r3d_nil_timer_poll,
}

R3d_Nil_State :: struct {
	using _: R3d_Backend_State,
	passes: int,
	shadow_passes: int,
	shadow_size: int,
	shadow_viewports: int,
	shadow_viewport: [3]int,
	draws: [R3d_Pass]int,
	instances: int,
	triangles: int,
	meshes_alive: int,
	mesh_vertex_updates: int,
	shaders_alive: int,
	custom_draws: int,
	last_globals: R3d_Globals,
	light_uploads: int,
	buffers_alive: int,
	buffer_instances_written: int,
	buffer_draws: int,
}

r3d_nil_init :: proc(s: ^R3d_Nil_State, rb_state: ^Render_Backend_State, max_instances: int, allocator: runtime.Allocator) -> bool {
	return true
}

r3d_nil_shutdown :: proc(s: ^R3d_Nil_State) {
}

r3d_nil_create_mesh :: proc(s: ^R3d_Nil_State, vertices: []R3d_Vertex, indices: []u32) -> (R3d_Backend_Mesh, bool) {
	s.meshes_alive += 1
	return {vertex_count = len(vertices), index_count = len(indices)}, true
}

r3d_nil_update_mesh_vertices :: proc(s: ^R3d_Nil_State, mesh: R3d_Backend_Mesh, first: int, vertices: []R3d_Vertex) {
	s.mesh_vertex_updates += len(vertices)
}

r3d_nil_destroy_mesh :: proc(s: ^R3d_Nil_State, mesh: R3d_Backend_Mesh) {
	s.meshes_alive -= 1
}

r3d_nil_create_shader :: proc(s: ^R3d_Nil_State, source: R3d_Shader_Source) -> (R3d_Backend_Shader, bool) {
	s.shaders_alive += 1
	return {program = 1, instance_texels = source.instance_texels}, true
}

r3d_nil_destroy_shader :: proc(s: ^R3d_Nil_State, shader: R3d_Backend_Shader) {
	s.shaders_alive -= 1
}

r3d_nil_upload_lights :: proc(s: ^R3d_Nil_State, textures: ^R3d_Light_Textures) {
	s.light_uploads += 1
}

r3d_nil_begin_pass :: proc(s: ^R3d_Nil_State, target: Render_Target_Handle, width, height: int, globals: ^R3d_Globals) {
	s.passes += 1
	s.last_globals = globals^
}

r3d_nil_end_pass :: proc(s: ^R3d_Nil_State) {
}

r3d_nil_begin_shadow_pass :: proc(s: ^R3d_Nil_State, size: int, globals: ^R3d_Globals) -> bool {
	s.shadow_passes += 1
	s.shadow_size = size
	return true
}

r3d_nil_end_shadow_pass :: proc(s: ^R3d_Nil_State) {
}

r3d_nil_create_instance_buffer :: proc(s: ^R3d_Nil_State, capacity: int, instance_texels: int) -> (R3d_Backend_Instance_Buffer, bool) {
	s.buffers_alive += 1
	return {capacity = capacity, instance_texels = instance_texels}, true
}

r3d_nil_update_instance_buffer :: proc(s: ^R3d_Nil_State, buffer: R3d_Backend_Instance_Buffer, first: int, data: rawptr, count: int) {
	s.buffer_instances_written += count
}

r3d_nil_destroy_instance_buffer :: proc(s: ^R3d_Nil_State, buffer: R3d_Backend_Instance_Buffer) {
	s.buffers_alive -= 1
}

r3d_nil_draw :: proc(
	s: ^R3d_Nil_State,
	mesh: R3d_Backend_Mesh,
	pass: R3d_Pass,
	shader: R3d_Backend_Shader,
	material: ^R3d_Material_Constants,
	albedo: Render_Backend_Texture,
	ramp: Render_Backend_Texture,
	maps: R3d_Backend_Maps,
	instances: rawptr,
	count: int,
	buffer: R3d_Backend_Instance_Buffer,
) {
	s.draws[pass] += 1

	if buffer.capacity > 0 {
		s.buffer_draws += 1
	}

	if shader != {} {
		s.custom_draws += 1
	}

	s.instances += count
	s.triangles += mesh.index_count / 3 * count
}

r3d_nil_read_pixels :: proc(s: ^R3d_Nil_State, target: Render_Target_Handle, width, height: int, format: Pixel_Format, out_rgba8: []u8, out_float: []f32) -> bool {
	return false
}

r3d_nil_timer_begin :: proc(s: ^R3d_Nil_State) -> bool {
	return false
}

r3d_nil_timer_end :: proc(s: ^R3d_Nil_State) {
}

r3d_nil_timer_poll :: proc(s: ^R3d_Nil_State) -> (ms: f32, ok: bool) {
	return 0, false
}

r3d_nil_shadow_viewport :: proc(s: ^R3d_Nil_State, x, y, size: int, globals: ^R3d_Globals) {
	s.shadow_viewports += 1
	s.shadow_viewport = {x, y, size}
}

r3d_nil_set_shader_uniforms :: proc(s: ^R3d_Nil_State, shader: R3d_Backend_Shader, values: [][4]f32) -> bool {
	return false
}
