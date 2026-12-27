// RENDER3D: the backend of the 3D layer. One implementation per karl2d render backend, each in its own new file. They share the device, window, swapchain and render targets of the karl2d backend through its state pointer, and own everything else.
package karl2d

import "base:runtime"

R3d_Backend_State :: struct {}

R3d_Backend_Interface :: struct #all_or_none {
	state_type: typeid,

	init: proc(
		s: ^R3d_Backend_State,
		rb_state: ^Render_Backend_State,
		max_instances: int,
		allocator: runtime.Allocator,
	) -> bool,

	shutdown: proc(s: ^R3d_Backend_State),

	create_mesh: proc(
		s: ^R3d_Backend_State,
		vertices: []R3d_Vertex,
		indices: []u32,
	) -> (R3d_Backend_Mesh, bool),

	destroy_mesh: proc(s: ^R3d_Backend_State, mesh: R3d_Backend_Mesh),

	update_mesh_vertices: proc(s: ^R3d_Backend_State, mesh: R3d_Backend_Mesh, first: int, vertices: []R3d_Vertex),

	// a shader from the source of the backend's family; false and a log line when it does not build or the family has no source
	create_shader: proc(s: ^R3d_Backend_State, source: R3d_Shader_Source) -> (R3d_Backend_Shader, bool),

	destroy_shader: proc(s: ^R3d_Backend_State, shader: R3d_Backend_Shader),

	set_shader_uniforms: proc(s: ^R3d_Backend_State, shader: R3d_Backend_Shader, values: [][4]f32) -> bool,

	create_instance_buffer: proc(s: ^R3d_Backend_State, capacity: int, instance_texels: int) -> (R3d_Backend_Instance_Buffer, bool),

	update_instance_buffer: proc(s: ^R3d_Backend_State, buffer: R3d_Backend_Instance_Buffer, first: int, data: rawptr, count: int),

	destroy_instance_buffer: proc(s: ^R3d_Backend_State, buffer: R3d_Backend_Instance_Buffer),

	upload_lights: proc(s: ^R3d_Backend_State, textures: ^R3d_Light_Textures),

	begin_pass: proc(
		s: ^R3d_Backend_State,
		target: Render_Target_Handle,
		width: int,
		height: int,
		globals: ^R3d_Globals,
	),

	end_pass: proc(s: ^R3d_Backend_State),

	begin_shadow_pass: proc(s: ^R3d_Backend_State, size: int, globals: ^R3d_Globals) -> bool,

	end_shadow_pass: proc(s: ^R3d_Backend_State),
	shadow_viewport: proc(s: ^R3d_Backend_State, x, y, size: int, globals: ^R3d_Globals),

	draw: proc(
		s: ^R3d_Backend_State,
		mesh: R3d_Backend_Mesh,
		pass: R3d_Pass,
		shader: R3d_Backend_Shader,
		material: ^R3d_Material_Constants,
		albedo: Render_Backend_Texture,
		ramp: Render_Backend_Texture,
		maps: R3d_Backend_Maps,
		instances: rawptr, // `count` instances of the shader's instance_texels (8 for the built-in one)
		count: int,
		buffer: R3d_Backend_Instance_Buffer,
	),

	read_pixels: proc(
		s: ^R3d_Backend_State,
		target: Render_Target_Handle,
		width: int,
		height: int,
		format: Pixel_Format,
		out_rgba8: []u8,
		out_float: []f32,
	) -> bool,

	timer_begin: proc(s: ^R3d_Backend_State) -> bool,

	timer_end: proc(s: ^R3d_Backend_State),

	timer_poll: proc(s: ^R3d_Backend_State) -> (ms: f32, ok: bool),
}
