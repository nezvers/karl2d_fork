// RENDER3D: 3D backend for WebGL2 (html5 export). The same design and the same shader source as the desktop GL backend, with the WebGL binding types and a GLSL ES 3.00 header. Owns its programs, buffers and samplers, uses the canvas context, framebuffers and textures of the karl2d WebGL backend.
#+build js
#+private package
package karl2d

import gl "vendor:wasm/WebGL"
import hm "core:container/handle_map"
import "base:runtime"
import "core:log"
import "core:math"
import "core:strings"

R3D_BACKEND_WEBGL :: R3d_Backend_Interface {
	state_type = R3d_WebGL_State,
	init = r3d_webgl_init,
	shutdown = r3d_webgl_shutdown,
	create_mesh = r3d_webgl_create_mesh,
	upload_lights = r3d_webgl_upload_lights,
	destroy_mesh = r3d_webgl_destroy_mesh,
	update_mesh_vertices = r3d_webgl_update_mesh_vertices,
	create_shader = r3d_webgl_create_shader,
	destroy_shader = r3d_webgl_destroy_shader,
	set_shader_uniforms = r3d_webgl_set_shader_uniforms,
	create_instance_buffer = r3d_webgl_create_instance_buffer,
	update_instance_buffer = r3d_webgl_update_instance_buffer,
	destroy_instance_buffer = r3d_webgl_destroy_instance_buffer,
	begin_pass = r3d_webgl_begin_pass,
	end_pass = r3d_webgl_end_pass,
	begin_shadow_pass = r3d_webgl_begin_shadow_pass,
	end_shadow_pass = r3d_webgl_end_shadow_pass,
	shadow_viewport = r3d_webgl_shadow_viewport,
	draw = r3d_webgl_draw,
	read_pixels = r3d_webgl_read_pixels,
	timer_begin = r3d_webgl_timer_begin,
	timer_end = r3d_webgl_timer_end,
	timer_poll = r3d_webgl_timer_poll,
}

R3D_COMMON_SHADER_WEBGL :: #load("render3d_shaders/r3d_common.glsl", string)
R3D_MESH_SHADER_WEBGL :: #load("render3d_shaders/r3d_mesh.glsl", string)

R3d_WebGL_State :: struct {
	using _: R3d_Backend_State,
	rb: ^WebGL_State,
	allocator: runtime.Allocator,
	max_instances: int,

	programs: [R3d_Pass]gl.Program,
	globals_buffer: gl.Buffer,
	material_buffer: gl.Buffer,
	instance_texture: gl.Texture,
	white_texture: gl.Texture,
	light_textures: [3]gl.Texture,
	sampler_point: gl.Sampler,
	sampler_linear: gl.Sampler,
	sampler_nearest: gl.Sampler,
	float_linear: bool, // OES_texture_float_linear: without it a 32 bit float texture with a linear filter is incomplete and reads as zeros (a phone's Mali)
	sampler_shadow: gl.Sampler,
	shadow_texture: gl.Texture,
	shadow_framebuffer: gl.Framebuffer,
	shadow_size: int,
}

// The program of a shader text (the built-in one, or the GLSL of a custom shader) behind the shared prelude
r3d_webgl_build_program :: proc(shader: string, pass: R3d_Pass, instance_texels: int = 0) -> (program: gl.Program, ok: bool) {
	header := "#version 300 es\nprecision highp float;\nprecision highp int;\nprecision highp sampler2D;\nprecision highp sampler2DShadow;\n"
	pass_defines := [R3d_Pass]string{.Main = "", .Outline = "#define R3D_OUTLINE\n", .Shadow = "#define R3D_SHADOW\n"}
	defines := pass_defines[pass]

	if instance_texels != 0 {
		defines = strings.concatenate({defines, "#define INSTANCE_TEXELS ", string([]byte{byte('0' + instance_texels)}), "\n"}, context.temp_allocator)
	}

	vertex := strings.concatenate({header, "#define R3D_VERTEX\n", defines, R3D_COMMON_SHADER_WEBGL, shader}, context.temp_allocator)
	fragment := strings.concatenate({header, "#define R3D_FRAGMENT\n", defines, R3D_COMMON_SHADER_WEBGL, shader}, context.temp_allocator)
	program, ok = gl.CreateProgramFromStrings({vertex}, {fragment})

	if !ok {
		return
	}

	gl.UseProgram(program)
	gl.Uniform1i(gl.GetUniformLocation(program, "instance_data"), 0)
	gl.Uniform1i(gl.GetUniformLocation(program, "albedo_tex"), 1)
	gl.Uniform1i(gl.GetUniformLocation(program, "ramp_tex"), 2)
	gl.Uniform1i(gl.GetUniformLocation(program, "light_data"), 3)
	gl.Uniform1i(gl.GetUniformLocation(program, "cluster_grid"), 4)
	gl.Uniform1i(gl.GetUniformLocation(program, "light_indices"), 5)
	gl.Uniform1i(gl.GetUniformLocation(program, "normal_tex"), 6)
	gl.Uniform1i(gl.GetUniformLocation(program, "emissive_tex"), 7)
	gl.Uniform1i(gl.GetUniformLocation(program, "occlusion_tex"), 8)
	gl.Uniform1i(gl.GetUniformLocation(program, "metal_tex"), 9)
	gl.Uniform1i(gl.GetUniformLocation(program, "user_tex"), 11)
	gl.Uniform1i(gl.GetUniformLocation(program, "shadow_map"), 10)
	gl.UniformBlockBinding(program, gl.GetUniformBlockIndex(program, "Globals"), 0)
	gl.UniformBlockBinding(program, gl.GetUniformBlockIndex(program, "Material"), 1)
	gl.UseProgram(0)
	return
}

r3d_webgl_create_shader :: proc(s: ^R3d_WebGL_State, source: R3d_Shader_Source) -> (R3d_Backend_Shader, bool) {
	if len(source.glsl) == 0 {
		log.error("This 3D backend compiles GLSL: R3d_Shader_Source.glsl is empty")
		return {}, false
	}

	program, ok := r3d_webgl_build_program(source.glsl, .Main, source.instance_texels)

	if !ok {
		log.error("The custom 3D shader failed to build")
		return {}, false
	}

	uniforms := gl.GetUniformLocation(program, "shader_uniforms")
	return {program = u32(program), instance_texels = source.instance_texels, uniforms = uniforms, has_uniforms = uniforms >= 0}, true
}

r3d_webgl_set_shader_uniforms :: proc(s: ^R3d_WebGL_State, shader: R3d_Backend_Shader, values: [][4]f32) -> bool {
	if !shader.has_uniforms {
		return false
	}

	gl.UseProgram(gl.Program(shader.program))
	gl.Uniform4fv(shader.uniforms, values)
	gl.UseProgram(0)
	return true
}

r3d_webgl_destroy_shader :: proc(s: ^R3d_WebGL_State, shader: R3d_Backend_Shader) {
	gl.DeleteProgram(gl.Program(shader.program))
}

r3d_webgl_create_instance_buffer :: proc(s: ^R3d_WebGL_State, capacity: int, instance_texels: int) -> (R3d_Backend_Instance_Buffer, bool) {
	per_row := R3D_INSTANCE_ROW_TEXELS / instance_texels
	rows := (capacity + per_row - 1) / per_row
	texture: gl.Texture
	texture = gl.CreateTexture()
	gl.BindTexture(gl.TEXTURE_2D, texture)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, R3D_INSTANCE_ROW_TEXELS, i32(rows), 0, gl.RGBA, gl.FLOAT, 0, nil)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	return {gl_texture = u32(texture), capacity = capacity, instance_texels = instance_texels}, true
}

r3d_webgl_update_instance_buffer :: proc(s: ^R3d_WebGL_State, buffer: R3d_Backend_Instance_Buffer, first: int, data: rawptr, count: int) {
	pieces, piece_count := r3d_instance_pieces(first, count, buffer.instance_texels)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, gl.Texture(buffer.gl_texture))

	for piece in pieces[:piece_count] {
		gl.TexSubImage2D(gl.TEXTURE_2D, 0, i32(piece.x), i32(piece.y), i32(piece.width), i32(piece.height), gl.RGBA, gl.FLOAT, piece.width * piece.height * 16, rawptr(uintptr(data) + uintptr(piece.offset)))
	}
}

r3d_webgl_destroy_instance_buffer :: proc(s: ^R3d_WebGL_State, buffer: R3d_Backend_Instance_Buffer) {
	texture := gl.Texture(buffer.gl_texture)
	gl.DeleteTexture(texture)
}

r3d_webgl_init :: proc(s: ^R3d_WebGL_State, rb_state: ^Render_Backend_State, max_instances: int, allocator: runtime.Allocator) -> bool {
	s.rb = (^WebGL_State)(rb_state)
	s.allocator = allocator
	s.max_instances = max_instances

	for pass in R3d_Pass {
		program, ok := r3d_webgl_build_program(R3D_MESH_SHADER_WEBGL, pass)

		if !ok {
			log.errorf("The 3D shader for pass %v failed to build", pass)
			return false
		}

		s.programs[pass] = program
	}

	gl.UseProgram(0)

	s.globals_buffer = gl.CreateBuffer()
	gl.BindBuffer(gl.UNIFORM_BUFFER, s.globals_buffer)
	gl.BufferData(gl.UNIFORM_BUFFER, size_of(R3d_Globals), nil, gl.DYNAMIC_DRAW)

	s.material_buffer = gl.CreateBuffer()
	gl.BindBuffer(gl.UNIFORM_BUFFER, s.material_buffer)
	gl.BufferData(gl.UNIFORM_BUFFER, size_of(R3d_Material_Constants), nil, gl.DYNAMIC_DRAW)
	gl.BindBuffer(gl.UNIFORM_BUFFER, 0)

	rows := (max_instances + R3D_INSTANCES_PER_ROW - 1) / R3D_INSTANCES_PER_ROW
	s.instance_texture = gl.CreateTexture()
	gl.BindTexture(gl.TEXTURE_2D, s.instance_texture)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, R3D_INSTANCE_ROW_TEXELS, i32(rows), 0, gl.RGBA, gl.FLOAT, 0, nil)

	white := [4]u8{255, 255, 255, 255}
	s.white_texture = gl.CreateTexture()
	gl.BindTexture(gl.TEXTURE_2D, s.white_texture)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, len(white), &white[0])
	gl.BindTexture(gl.TEXTURE_2D, 0)

	for i in 0 ..< 3 {
		s.light_textures[i] = gl.CreateTexture()
		gl.BindTexture(gl.TEXTURE_2D, s.light_textures[i])
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, R3D_DATA_TEXTURE_WIDTH, R3D_DATA_TEXTURE_HEIGHT, 0, gl.RGBA, gl.FLOAT, 0, nil)
	}

	gl.BindTexture(gl.TEXTURE_2D, 0)

	s.sampler_point = gl.CreateSampler()
	gl.SamplerParameteri(s.sampler_point, gl.TEXTURE_MIN_FILTER, i32(gl.NEAREST))
	gl.SamplerParameteri(s.sampler_point, gl.TEXTURE_MAG_FILTER, i32(gl.NEAREST))
	gl.SamplerParameteri(s.sampler_point, gl.TEXTURE_WRAP_S, i32(gl.CLAMP_TO_EDGE))
	gl.SamplerParameteri(s.sampler_point, gl.TEXTURE_WRAP_T, i32(gl.CLAMP_TO_EDGE))

	s.sampler_linear = gl.CreateSampler()
	gl.SamplerParameteri(s.sampler_linear, gl.TEXTURE_MIN_FILTER, i32(gl.LINEAR))
	gl.SamplerParameteri(s.sampler_linear, gl.TEXTURE_MAG_FILTER, i32(gl.LINEAR))
	gl.SamplerParameteri(s.sampler_linear, gl.TEXTURE_WRAP_S, i32(gl.REPEAT))
	gl.SamplerParameteri(s.sampler_linear, gl.TEXTURE_WRAP_T, i32(gl.REPEAT))

	s.sampler_nearest = gl.CreateSampler()
	gl.SamplerParameteri(s.sampler_nearest, gl.TEXTURE_MIN_FILTER, i32(gl.NEAREST))
	gl.SamplerParameteri(s.sampler_nearest, gl.TEXTURE_MAG_FILTER, i32(gl.NEAREST))
	gl.SamplerParameteri(s.sampler_nearest, gl.TEXTURE_WRAP_S, i32(gl.REPEAT))
	gl.SamplerParameteri(s.sampler_nearest, gl.TEXTURE_WRAP_T, i32(gl.REPEAT))

	s.sampler_shadow = gl.CreateSampler()
	gl.SamplerParameteri(s.sampler_shadow, gl.TEXTURE_MIN_FILTER, i32(gl.LINEAR))
	gl.SamplerParameteri(s.sampler_shadow, gl.TEXTURE_MAG_FILTER, i32(gl.LINEAR))
	gl.SamplerParameteri(s.sampler_shadow, gl.TEXTURE_WRAP_S, i32(gl.CLAMP_TO_EDGE))
	gl.SamplerParameteri(s.sampler_shadow, gl.TEXTURE_WRAP_T, i32(gl.CLAMP_TO_EDGE))
	gl.SamplerParameteri(s.sampler_shadow, gl.TEXTURE_COMPARE_MODE, i32(gl.COMPARE_REF_TO_TEXTURE))
	gl.SamplerParameteri(s.sampler_shadow, gl.TEXTURE_COMPARE_FUNC, i32(gl.GEQUAL))

	s.float_linear = gl.IsExtensionSupported("OES_texture_float_linear")
	if s.float_linear { gl.GetExtension("OES_texture_float_linear") }

	s.shadow_framebuffer = gl.CreateFramebuffer()
	return r3d_webgl_shadow_resize(s, 1)
}

r3d_webgl_shadow_resize :: proc(s: ^R3d_WebGL_State, size: int) -> bool {
	if s.shadow_texture != 0 {
		gl.DeleteTexture(s.shadow_texture)
	}

	s.shadow_texture = gl.CreateTexture()
	gl.BindTexture(gl.TEXTURE_2D, s.shadow_texture)
	gl.TexStorage2D(gl.TEXTURE_2D, 1, gl.DEPTH_COMPONENT24, i32(size), i32(size))
	gl.BindTexture(gl.TEXTURE_2D, 0)
	gl.BindFramebuffer(gl.FRAMEBUFFER, s.shadow_framebuffer)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.TEXTURE_2D, s.shadow_texture, 0)
	gl.DrawBuffers({gl.NONE})
	gl.ReadBuffer(gl.NONE)
	complete := gl.CheckFramebufferStatus(gl.FRAMEBUFFER) == gl.FRAMEBUFFER_COMPLETE
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)

	if !complete {
		log.errorf("The 3D shadow map of %v texels is not a complete framebuffer", size)
		return false
	}

	s.shadow_size = size
	return true
}

r3d_webgl_begin_shadow_pass :: proc(s: ^R3d_WebGL_State, size: int, globals: ^R3d_Globals) -> bool {
	if size != s.shadow_size && !r3d_webgl_shadow_resize(s, size) {
		return false
	}

	gl.ActiveTexture(gl.TEXTURE10)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	gl.BindFramebuffer(gl.FRAMEBUFFER, s.shadow_framebuffer)
	gl.Viewport(0, 0, i32(size), i32(size))
	gl.Disable(gl.SCISSOR_TEST)
	gl.Disable(gl.BLEND)
	gl.Enable(gl.DEPTH_TEST)
	gl.DepthFunc(gl.GEQUAL)
	gl.DepthMask(true)
	gl.Clear(u32(gl.DEPTH_BUFFER_BIT))
	gl.FrontFace(gl.CCW)
	r3d_webgl_bind_frame(s, globals)
	return true
}

r3d_webgl_end_shadow_pass :: proc(s: ^R3d_WebGL_State) {
	r3d_webgl_end_pass(s)
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
}

r3d_webgl_shutdown :: proc(s: ^R3d_WebGL_State) {
	for program in s.programs {
		gl.DeleteProgram(program)
	}

	gl.DeleteBuffer(s.globals_buffer)
	gl.DeleteBuffer(s.material_buffer)
	gl.DeleteTexture(s.instance_texture)
	gl.DeleteTexture(s.white_texture)

	for texture in s.light_textures {
		gl.DeleteTexture(texture)
	}

	gl.DeleteSampler(s.sampler_point)
	gl.DeleteSampler(s.sampler_linear)
	gl.DeleteSampler(s.sampler_nearest)
	gl.DeleteSampler(s.sampler_shadow)
	gl.DeleteTexture(s.shadow_texture)
	gl.DeleteFramebuffer(s.shadow_framebuffer)
}

r3d_webgl_create_mesh :: proc(s: ^R3d_WebGL_State, vertices: []R3d_Vertex, indices: []u32) -> (R3d_Backend_Mesh, bool) {
	mesh: R3d_Backend_Mesh

	vertex_array := gl.CreateVertexArray()
	gl.BindVertexArray(vertex_array)

	vertex_buffer := gl.CreateBuffer()
	gl.BindBuffer(gl.ARRAY_BUFFER, vertex_buffer)
	gl.BufferData(gl.ARRAY_BUFFER, len(vertices) * size_of(R3d_Vertex), raw_data(vertices), gl.STATIC_DRAW)

	stride := size_of(R3d_Vertex)
	gl.EnableVertexAttribArray(0)
	gl.VertexAttribPointer(0, 3, gl.FLOAT, false, stride, offset_of(R3d_Vertex, position))
	gl.EnableVertexAttribArray(1)
	gl.VertexAttribPointer(1, 3, gl.FLOAT, false, stride, offset_of(R3d_Vertex, normal))
	gl.EnableVertexAttribArray(2)
	gl.VertexAttribPointer(2, 2, gl.FLOAT, false, stride, offset_of(R3d_Vertex, uv))
	gl.EnableVertexAttribArray(3)
	gl.VertexAttribPointer(3, 4, gl.UNSIGNED_BYTE, true, stride, offset_of(R3d_Vertex, color))
	gl.EnableVertexAttribArray(4)
	gl.VertexAttribIPointer(4, 4, gl.UNSIGNED_BYTE, stride, offset_of(R3d_Vertex, joints))
	gl.EnableVertexAttribArray(5)
	gl.VertexAttribPointer(5, 4, gl.UNSIGNED_BYTE, true, stride, offset_of(R3d_Vertex, weights))
	gl.EnableVertexAttribArray(6)
	gl.VertexAttribPointer(6, 4, gl.BYTE, true, stride, offset_of(R3d_Vertex, outline_normal))

	index_buffer := gl.CreateBuffer()
	gl.BindBuffer(gl.ELEMENT_ARRAY_BUFFER, index_buffer)
	gl.BufferData(gl.ELEMENT_ARRAY_BUFFER, len(indices) * size_of(u32), raw_data(indices), gl.STATIC_DRAW)

	gl.BindVertexArray(0)
	gl.BindBuffer(gl.ARRAY_BUFFER, 0)

	mesh.vertex_array = u32(vertex_array)
	mesh.vertex_buffer = rawptr(uintptr(u32(vertex_buffer)))
	mesh.index_buffer = rawptr(uintptr(u32(index_buffer)))
	mesh.vertex_count = len(vertices)
	mesh.index_count = len(indices)
	return mesh, true
}

r3d_webgl_update_mesh_vertices :: proc(s: ^R3d_WebGL_State, mesh: R3d_Backend_Mesh, first: int, vertices: []R3d_Vertex) {
	gl.BindBuffer(gl.ARRAY_BUFFER, gl.Buffer(u32(uintptr(mesh.vertex_buffer))))
	gl.BufferSubData(gl.ARRAY_BUFFER, uintptr(first * size_of(R3d_Vertex)), len(vertices) * size_of(R3d_Vertex), raw_data(vertices))
	gl.BindBuffer(gl.ARRAY_BUFFER, 0)
}

r3d_webgl_destroy_mesh :: proc(s: ^R3d_WebGL_State, mesh: R3d_Backend_Mesh) {
	gl.DeleteBuffer(gl.Buffer(u32(uintptr(mesh.vertex_buffer))))
	gl.DeleteBuffer(gl.Buffer(u32(uintptr(mesh.index_buffer))))
	gl.DeleteVertexArray(gl.VertexArrayObject(mesh.vertex_array))
}

r3d_webgl_upload_lights :: proc(s: ^R3d_WebGL_State, textures: ^R3d_Light_Textures) {
	sources := [3]^R3d_Data_Texture{&textures.lights, &textures.grid, &textures.indices}
	gl.ActiveTexture(gl.TEXTURE3)

	for source, i in sources {
		gl.BindTexture(gl.TEXTURE_2D, s.light_textures[i])
		gl.TexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, R3D_DATA_TEXTURE_WIDTH, R3D_DATA_TEXTURE_HEIGHT, gl.RGBA, gl.FLOAT, size_of(R3d_Data_Texture), &source[0])
	}

	gl.BindTexture(gl.TEXTURE_2D, 0)
	gl.ActiveTexture(gl.TEXTURE0)
}

r3d_webgl_begin_pass :: proc(s: ^R3d_WebGL_State, target: Render_Target_Handle, width, height: int, globals: ^R3d_Globals) {

	if rt := hm.get(&s.rb.render_targets, target); rt != nil {
		gl.BindFramebuffer(gl.FRAMEBUFFER, rt.framebuffer)
		gl.Viewport(0, 0, i32(rt.width), i32(rt.height))
	} else {
		gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
		gl.Viewport(0, 0, i32(s.rb.width), i32(s.rb.height))
	}

	gl.Disable(gl.SCISSOR_TEST)
	gl.Disable(gl.BLEND)
	gl.Enable(gl.DEPTH_TEST)
	gl.DepthFunc(gl.GEQUAL)
	gl.DepthMask(true)
	gl.Enable(gl.CULL_FACE)
	gl.FrontFace(gl.CCW)
	r3d_webgl_bind_frame(s, globals)
	gl.ActiveTexture(gl.TEXTURE10)
	gl.BindTexture(gl.TEXTURE_2D, s.shadow_texture)
	gl.BindSampler(gl.Enum(10), s.sampler_shadow)
	gl.ActiveTexture(gl.TEXTURE0)
}

r3d_webgl_bind_frame :: proc(s: ^R3d_WebGL_State, globals: ^R3d_Globals) {
	gl.BindBuffer(gl.UNIFORM_BUFFER, s.globals_buffer)
	gl.BufferData(gl.UNIFORM_BUFFER, size_of(R3d_Globals), globals, gl.DYNAMIC_DRAW)
	gl.BindBuffer(gl.UNIFORM_BUFFER, 0)
	gl.BindBufferBase(gl.UNIFORM_BUFFER, 0, s.globals_buffer)
	gl.BindBufferBase(gl.UNIFORM_BUFFER, 1, s.material_buffer)

	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, s.instance_texture)
	gl.BindSampler(gl.Enum(0), s.sampler_point)
	gl.BindSampler(gl.Enum(1), s.sampler_linear)
	gl.BindSampler(gl.Enum(2), s.sampler_linear)
	gl.BindSampler(gl.Enum(6), s.sampler_linear)
	gl.BindSampler(gl.Enum(7), s.sampler_linear)
	gl.BindSampler(gl.Enum(8), s.sampler_linear)
	gl.BindSampler(gl.Enum(9), s.sampler_linear)
	gl.BindSampler(gl.Enum(11), s.sampler_linear)

	for i in 0 ..< 3 {
		gl.ActiveTexture(gl.Enum(u32(gl.TEXTURE3) + u32(i)))
		gl.BindTexture(gl.TEXTURE_2D, s.light_textures[i])
		gl.BindSampler(gl.Enum(3 + i), s.sampler_point)
	}

	gl.ActiveTexture(gl.TEXTURE0)
}

r3d_webgl_end_pass :: proc(s: ^R3d_WebGL_State) {
	for unit in 0 ..< 12 {
		gl.ActiveTexture(gl.Enum(u32(gl.TEXTURE0) + u32(unit)))
		gl.BindTexture(gl.TEXTURE_2D, 0)
		gl.BindSampler(gl.Enum(unit), 0)
	}

	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindVertexArray(0)
	gl.UseProgram(0)
	gl.BindBufferBase(gl.UNIFORM_BUFFER, 0, 0)
	gl.BindBufferBase(gl.UNIFORM_BUFFER, 1, 0)
	gl.Disable(gl.CULL_FACE)
	gl.Enable(gl.BLEND)
	gl.DepthFunc(gl.GEQUAL)
	gl.DepthMask(true)
}

// The sampler a texture is read with: `wanted`, except a 32 bit float texture where the device cannot filter them (then nearest, which the
// shaders that read float atlases and depth by texel fetch want anyway)
r3d_webgl_sampler :: proc(s: ^R3d_WebGL_State, texture: Render_Backend_Texture, wanted: gl.Sampler) -> gl.Sampler {
	if s.float_linear || wanted != s.sampler_linear {
		return wanted
	}

	if tex := hm.get(&s.rb.textures, texture); tex != nil {
		#partial switch tex.format {
		case .RGBA_32_Float, .RGB_32_Float, .RG_32_Float, .R_32_Float:
			return s.sampler_nearest
		}
	}

	return wanted
}

r3d_webgl_native_texture :: proc(s: ^R3d_WebGL_State, texture: Render_Backend_Texture) -> gl.Texture {
	if tex := hm.get(&s.rb.textures, texture); tex != nil {
		return tex.id
	}

	return s.white_texture
}

r3d_webgl_draw :: proc(
	s: ^R3d_WebGL_State,
	mesh: R3d_Backend_Mesh,
	pass: R3d_Pass,
	shader: R3d_Backend_Shader,
	material: ^R3d_Material_Constants,
	albedo: Render_Backend_Texture,
	ramp: Render_Backend_Texture,
	maps: R3d_Backend_Maps,
	instances: rawptr,
	count_in: int,
	buffer: R3d_Backend_Instance_Buffer,
) {
	count := min(count_in, buffer.capacity if buffer.capacity > 0 else s.max_instances)
	texels := shader.instance_texels if shader.instance_texels != 0 else R3D_INSTANCE_TEXELS
	per_row := R3D_INSTANCE_ROW_TEXELS / texels

	gl.BindBuffer(gl.UNIFORM_BUFFER, s.material_buffer)
	gl.BufferData(gl.UNIFORM_BUFFER, size_of(R3d_Material_Constants), material, gl.DYNAMIC_DRAW)
	gl.BindBuffer(gl.UNIFORM_BUFFER, 0)
	gl.BindBufferBase(gl.UNIFORM_BUFFER, 1, s.material_buffer)

	gl.ActiveTexture(gl.TEXTURE0)

	if buffer.capacity > 0 {
		gl.BindTexture(gl.TEXTURE_2D, gl.Texture(buffer.gl_texture))
	} else {
		gl.BindTexture(gl.TEXTURE_2D, s.instance_texture)
	}

	full_rows := 0 if buffer.capacity > 0 else count / per_row
	rest := 0 if buffer.capacity > 0 else count % per_row

	if full_rows > 0 {
		gl.TexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, i32(per_row * texels), i32(full_rows), gl.RGBA, gl.FLOAT, full_rows * per_row * texels * 16, instances)
	}

	if rest > 0 {
		gl.TexSubImage2D(gl.TEXTURE_2D, 0, 0, i32(full_rows), i32(rest * texels), 1, gl.RGBA, gl.FLOAT, rest * texels * 16, rawptr(uintptr(instances) + uintptr(full_rows * per_row * texels * 16)))
	}

	gl.ActiveTexture(gl.TEXTURE1)
	gl.BindTexture(gl.TEXTURE_2D, r3d_webgl_native_texture(s, albedo))
	gl.ActiveTexture(gl.TEXTURE2)
	gl.BindTexture(gl.TEXTURE_2D, r3d_webgl_native_texture(s, ramp))
	gl.ActiveTexture(gl.TEXTURE6)
	gl.BindTexture(gl.TEXTURE_2D, r3d_webgl_native_texture(s, maps.normal))
	gl.ActiveTexture(gl.TEXTURE7)
	gl.BindTexture(gl.TEXTURE_2D, r3d_webgl_native_texture(s, maps.emissive))
	gl.ActiveTexture(gl.TEXTURE8)
	gl.BindTexture(gl.TEXTURE_2D, r3d_webgl_native_texture(s, maps.occlusion))
	gl.ActiveTexture(gl.TEXTURE9)
	gl.BindTexture(gl.TEXTURE_2D, r3d_webgl_native_texture(s, maps.metal))
	gl.ActiveTexture(gl.TEXTURE11)
	gl.BindTexture(gl.TEXTURE_2D, r3d_webgl_native_texture(s, maps.user))
	gl.ActiveTexture(gl.TEXTURE0)

	cull_back := pass != .Outline
	gl.CullFace(gl.BACK if cull_back else gl.FRONT)

	material_sampler := s.sampler_nearest if material.pipeline.z > 0.5 else s.sampler_linear
	gl.BindSampler(gl.Enum(1), r3d_webgl_sampler(s, albedo, material_sampler))
	gl.BindSampler(gl.Enum(2), r3d_webgl_sampler(s, ramp, s.sampler_linear))
	gl.BindSampler(gl.Enum(6), r3d_webgl_sampler(s, maps.normal, material_sampler))
	gl.BindSampler(gl.Enum(7), r3d_webgl_sampler(s, maps.emissive, material_sampler))
	gl.BindSampler(gl.Enum(8), r3d_webgl_sampler(s, maps.occlusion, material_sampler))
	gl.BindSampler(gl.Enum(9), r3d_webgl_sampler(s, maps.metal, material_sampler))
	gl.BindSampler(gl.Enum(11), r3d_webgl_sampler(s, maps.user, material_sampler))

	if pass == .Shadow || (pass == .Main && material.pipeline.x > 0.5) {
		gl.Disable(gl.CULL_FACE)
	} else {
		gl.Enable(gl.CULL_FACE)
	}

	if pass == .Main && material.pipeline.y > 0.5 {
		gl.Enable(gl.BLEND)

		if material.pipeline.y > 3.5 {
			gl.BlendFuncSeparate(gl.ONE, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
		} else if material.pipeline.y > 2.5 {
			gl.BlendFuncSeparate(gl.SRC_ALPHA, gl.ONE, gl.ZERO, gl.ONE)
		} else if material.pipeline.y > 1.5 {
			gl.BlendFuncSeparate(gl.ONE, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE)
		} else {
			gl.BlendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE)
		}
		gl.DepthMask(false)
	} else {
		gl.Disable(gl.BLEND)
		gl.DepthMask(true)
	}

	gl.UseProgram(gl.Program(shader.program) if shader.program != 0 else s.programs[pass])
	gl.BindVertexArray(gl.VertexArrayObject(mesh.vertex_array))
	// pipeline.w: 1 alpha to coverage, 2 depth only, 3 depth test always; each on for this draw only
	coverage := pass == .Main && material.pipeline.w > 0.5 && material.pipeline.w < 1.5
	no_color := pass == .Main && material.pipeline.w > 1.5 && material.pipeline.w < 2.5
	always := pass == .Main && material.pipeline.w > 2.5
	if always { gl.DepthFunc(gl.ALWAYS) }
	if coverage { gl.Enable(gl.SAMPLE_ALPHA_TO_COVERAGE) }
	if no_color { gl.ColorMask(false, false, false, false) }
	gl.DrawElementsInstanced(gl.TRIANGLES, mesh.index_count, gl.UNSIGNED_INT, 0, count)
	if coverage { gl.Disable(gl.SAMPLE_ALPHA_TO_COVERAGE) }
	if no_color { gl.ColorMask(true, true, true, true) }
	if always { gl.DepthFunc(gl.GEQUAL) }
}

r3d_webgl_read_pixels :: proc(s: ^R3d_WebGL_State, target: Render_Target_Handle, width, height: int, format: Pixel_Format, out_rgba8: []u8, out_float: []f32) -> bool {
	gl.PixelStorei(gl.PACK_ALIGNMENT, 1)

	if rt := hm.get(&s.rb.render_targets, target); rt != nil {
		if rt.samples > 1 {
			log.error("r3d_read_pixels does not resolve multisampled targets")
			return false
		}

		gl.BindFramebuffer(gl.FRAMEBUFFER, rt.framebuffer)
		row := width * 4

		if format == .RGBA_8_Norm {
			pixels := make([]u8, width * height * 4, context.temp_allocator)
			gl.ReadPixelsSlice(0, 0, i32(width), i32(height), gl.RGBA, gl.UNSIGNED_BYTE, pixels)

			for y in 0 ..< height {
				copy(out_rgba8[y * row:][:row], pixels[(height - 1 - y) * row:][:row])
			}
		} else {
			pixels := make([]f32, width * height * 4, context.temp_allocator)
			gl.ReadPixelsSlice(0, 0, i32(width), i32(height), gl.RGBA, gl.FLOAT, pixels)

			for y in 0 ..< height {
				if out_float != nil {
					copy(out_float[y * row:][:row], pixels[(height - 1 - y) * row:][:row])
					continue
				}

				for i in 0 ..< row {
					out_rgba8[y * row + i] = u8(math.round(clamp(pixels[(height - 1 - y) * row + i], 0, 1) * 255))
				}
			}
		}

		gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
		return true
	}

	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	pixels := make([]u8, width * height * 4, context.temp_allocator)
	gl.ReadPixelsSlice(0, 0, i32(width), i32(height), gl.RGBA, gl.UNSIGNED_BYTE, pixels)

	for y in 0 ..< height {
		source := pixels[(height - 1 - y) * width * 4:][:width * 4]
		copy(out_rgba8[y * width * 4:][:width * 4], source)
	}

	return true
}

r3d_webgl_timer_begin :: proc(s: ^R3d_WebGL_State) -> bool {
	return false
}

r3d_webgl_timer_end :: proc(s: ^R3d_WebGL_State) {
}

r3d_webgl_timer_poll :: proc(s: ^R3d_WebGL_State) -> (ms: f32, ok: bool) {
	return 0, false
}

r3d_webgl_shadow_viewport :: proc(s: ^R3d_WebGL_State, x, y, size: int, globals: ^R3d_Globals) {
	gl.Viewport(i32(x), i32(y), i32(size), i32(size))
	r3d_webgl_bind_frame(s, globals)
}
