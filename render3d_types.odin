// RENDER3D: types of the 3D layer (see RENDER3D.md). New file, no upstream lines changed.
package karl2d

R3D_INSTANCE_TEXELS :: 8
R3D_INSTANCE_ROW_TEXELS :: 1024
R3D_INSTANCES_PER_ROW :: R3D_INSTANCE_ROW_TEXELS / R3D_INSTANCE_TEXELS
R3D_DEFAULT_MAX_INSTANCES :: 16384

R3d_Mesh :: distinct Handle

// A custom shader (`r3d_shader_create`), one for several materials. A material without one (the zero handle) uses the built-in toon shader.
R3d_Shader :: distinct Handle
R3d_Instance_Buffer :: distinct Handle

R3d_Blend_Mode :: enum u8 {
	Alpha,
	Premultiplied,
	Additive,
	// premultiplied, and the target's alpha takes the coverage (ONE, ONE_MINUS_SRC_ALPHA on alpha too; the others keep it): an offscreen layer
	// cleared to 0 ends with what it covers in alpha and is laid over a picture with one more premultiplied draw
	Premultiplied_Coverage,
}

// The source of a custom shader for each backend family: `glsl` for the GL and WebGL2 backends, `hlsl` for D3D11. A backend compiles the source of its family behind the shared prelude
// (`render3d_shaders/r3d_common.glsl`, `r3d_common_d3d11.hlsl`: uniform blocks, samplers, vertex input, instance helpers). The GLSL is one text for both stages (`#ifdef R3D_VERTEX` and
// `#ifdef R3D_FRAGMENT`, each with its own `main`), the HLSL defines `vs_main` and `ps_main`. See RENDER3D.md, "Custom shaders".
R3d_Shader_Source :: struct {
	glsl: string,
	hlsl: string,
	// texels (16 bytes each) of one instance in the instance texture, 1 to 8; 0 = 8, the size of `R3d_Instance`. A shader that needs less sets it and is drawn with
	// `r3d_draw_packed`: its prelude then has `INSTANCE_TEXELS` and `INSTANCES_PER_ROW` of that size.
	instance_texels: int,
}

R3d_Vertex :: struct {
	position: Vec3,
	normal: Vec3,
	uv: Vec2,
	color: Color,
	joints: [4]u8,
	weights: [4]u8,
	outline_normal: [4]i8,
}

R3d_Instance :: struct {
	row0: [4]f32,
	row1: [4]f32,
	row2: [4]f32,
	tint: [4]f32,
	params: [4][4]f32,
}

#assert(size_of(R3d_Instance) == R3D_INSTANCE_TEXELS * 16)
#assert(size_of(R3d_Vertex) == 48)

R3d_Camera :: struct {
	position: Vec3,
	target: Vec3,
	up: Vec3,
	fov_y_degrees: f32,
	near: f32,
	far: f32,
	orthographic: bool,
	ortho_height: f32,
}

R3d_Shadow_Mode :: enum u8 {
	Off,
	Simple,
	Cascaded,
}

R3d_Shadow :: struct {
	mode: R3d_Shadow_Mode,
	distance: f32,
	size: int,
	strength: f32,
	cascades: int,
	split_near: f32,
	split_lambda: f32,
	soft: bool,
}

R3D_SHADOW_DISTANCE :: 30
R3D_SHADOW_SIZE :: 2048
R3D_SHADOW_CASCADES_MAX :: 4
R3D_SHADOW_CASCADED_DISTANCE :: 60
R3D_SHADOW_CASCADED_SIZE :: 4096
R3D_SHADOW_SPLIT_LAMBDA :: 0.5
R3D_SHADOW_CASTER_MARGIN :: 50

R3d_Environment :: struct {
	sun_direction: Vec3,
	sun_color: Vec3,
	ambient_sky: Vec3,
	ambient_ground: Vec3,
	fog_color: Vec3,
	fog_density: f32,
	fog_start: f32,
	fog_height_falloff: f32,
	wind_direction: Vec3,
	wind_strength: f32,
	wind_frequency: f32,
	wind_gust: f32,
	time_override: Maybe(f32),
	shadow: R3d_Shadow,
	user: [4][4]f32,
}

R3d_Material :: struct {
	tint: [4]f32,
	albedo: Texture,
	ramp: Texture,
	normal_map: Texture,
	normal_scale: f32,
	emissive: Vec3,
	emissive_map: Texture,
	occlusion_map: Texture,
	occlusion_strength: f32,
	metallic: f32,
	roughness: f32,
	metal: bool,
	metal_map: Texture,
	double_sided: bool,
	blend: bool,
	blend_mode: R3d_Blend_Mode,
	nearest: bool,
	// an opaque material whose shader writes a coverage into alpha (a traced silhouette): on a multisampled target the alpha
	// picks the samples it covers (alpha to coverage); one sample turns it into an alpha test
	alpha_to_coverage: bool,
	// writes depth only, no colour (a depth prepass into the target the shading pass draws into next, so each sample is shaded
	// once); an opaque material, not blended
	depth_only: bool,
	// the depth test always passes (depth is still written): a draw that sets the depth of a region to its own, as a clear of a tile
	// of a render texture that holds several views; an opaque material, not blended, not with depth_only
	depth_always: bool,
	toon_bands: f32,
	toon_softness: f32,
	toon_ramp_mix: f32,
	shade_floor: f32,
	rim_color: Vec3,
	rim_power: f32,
	rim_threshold: f32,
	rim_softness: f32,
	specular_color: Vec3,
	specular_power: f32,
	outline_color: [4]f32,
	outline_width: f32,
	use_vertex_color: bool,
	unlit: bool,
	cutout: f32,
	wind_weight: f32,
	wind_height: f32,
	// a custom shader in place of the built-in one (it draws the main pass only, no outline) and four vec4 of its own, `material_user[4]` in the shader
	shader: R3d_Shader,
	user: [4][4]f32,
	user_texture: Texture,
}

R3d_Globals :: struct #align(16) {
	view_proj: matrix[4,4]f32,
	view: matrix[4,4]f32,
	camera_position: [4]f32,
	time: [4]f32,
	viewport: [4]f32,
	sun_direction: [4]f32,
	sun_color: [4]f32,
	ambient_sky: [4]f32,
	ambient_ground: [4]f32,
	fog_color: [4]f32,
	fog_params: [4]f32,
	wind: [4]f32,
	wind_params: [4]f32,
	lights: [4]f32,
	cluster: [4]f32,
	sun_shadow_matrices: [R3D_SHADOW_CASCADES_MAX]matrix[4,4]f32,
	sun_shadow_info: [4]f32,
	sun_shadow_params: [4]f32,
	sun_shadow_splits: [4]f32,
	sun_shadow_texels: [4]f32,
	sun_shadow_biases: [4]f32,
	sun_shadow_kernel: [4]f32,
	user: [4][4]f32,
}

R3d_Material_Constants :: struct #align(16) {
	tint: [4]f32,
	toon: [4]f32,
	rim_color: [4]f32,
	rim_params: [4]f32,
	specular: [4]f32,
	outline_color: [4]f32,
	outline_params: [4]f32,
	flags: [4]f32,
	wind: [4]f32,
	normal: [4]f32,
	emissive: [4]f32,
	surface: [4]f32,
	pipeline: [4]f32,
	user: [4][4]f32,
}

R3d_Backend_Maps :: struct {
	normal: Render_Backend_Texture,
	emissive: Render_Backend_Texture,
	occlusion: Render_Backend_Texture,
	metal: Render_Backend_Texture,
	user: Render_Backend_Texture,
}

#assert(size_of(R3d_Globals) % 16 == 0)
#assert(size_of(R3d_Material_Constants) == 272)

R3d_Pass :: enum {
	Main,
	Outline,
	Shadow,
}

R3d_Backend_Mesh :: struct {
	vertex_buffer: rawptr,
	index_buffer: rawptr,
	vertex_array: u32,
	vertex_count: int,
	index_count: int,
}

// What a backend keeps of a custom shader: GL programs are `program`, D3D11 stages are `vertex` and `pixel`. All zero is the built-in shader.
R3d_Backend_Shader :: struct {
	program: u32,
	vertex: rawptr,
	pixel: rawptr,
	instance_texels: int, // 0 = R3D_INSTANCE_TEXELS
	uniforms: i32,
	has_uniforms: bool,
}

R3d_Backend_Instance_Buffer :: struct {
	texture: rawptr,
	view: rawptr,
	gl_texture: u32,
	capacity: int,
	instance_texels: int,
}

R3D_TIMER_QUERIES :: 4

R3d_Timer_Ring :: struct {
	pending: [R3D_TIMER_QUERIES]bool,
	next: int,
	oldest: int,
	last_ms: f32,
	ready: bool,
}

R3d_Instance_Buffer_Object :: struct {
	handle: R3d_Instance_Buffer,
	native: R3d_Backend_Instance_Buffer,
}

R3d_Instance_Piece :: struct {
	x: int,
	y: int,
	width: int,
	height: int,
	offset: int,
}

R3D_INSTANCE_BUFFER_MAX_ROWS :: 16384

r3d_instance_pieces :: proc(first, count, instance_texels: int) -> (pieces: [3]R3d_Instance_Piece, piece_count: int) {
	per_row := R3D_INSTANCE_ROW_TEXELS / instance_texels
	stride := instance_texels * 16
	at := first
	remaining := count
	offset := 0

	if remaining > 0 && at % per_row != 0 {
		in_row := min(remaining, per_row - at % per_row)
		pieces[piece_count] = {x = (at % per_row) * instance_texels, y = at / per_row, width = in_row * instance_texels, height = 1, offset = offset}
		piece_count += 1
		at += in_row
		remaining -= in_row
		offset += in_row * stride
	}

	if remaining >= per_row {
		rows := remaining / per_row
		pieces[piece_count] = {x = 0, y = at / per_row, width = per_row * instance_texels, height = rows, offset = offset}
		piece_count += 1
		at += rows * per_row
		remaining -= rows * per_row
		offset += rows * per_row * stride
	}

	if remaining > 0 {
		pieces[piece_count] = {x = 0, y = at / per_row, width = remaining * instance_texels, height = 1, offset = offset}
		piece_count += 1
	}

	return
}

R3d_Shader_Object :: struct {
	handle: R3d_Shader,
	native: R3d_Backend_Shader,
}

R3d_Mesh_Object :: struct {
	handle: R3d_Mesh,
	native: R3d_Backend_Mesh,
}

R3D_MESH_NONE :: R3d_Mesh {}

r3d_material_default :: proc() -> R3d_Material {
	return {
		tint = {1, 1, 1, 1},
		toon_bands = 3,
		toon_softness = 0.04,
		shade_floor = 0.25,
		rim_color = {0.8, 0.9, 1},
		rim_power = 3,
		rim_threshold = 0.55,
		rim_softness = 0.08,
		specular_power = 0,
		outline_color = {0.05, 0.04, 0.07, 1},
		outline_width = 0,
		cutout = 0,
		wind_height = 1,
	}
}

r3d_environment_default :: proc() -> R3d_Environment {
	return {
		sun_direction = {0.4, 0.8, 0.5},
		sun_color = {1, 0.96, 0.88},
		ambient_sky = {0.45, 0.55, 0.75},
		ambient_ground = {0.25, 0.22, 0.2},
		fog_color = {0.7, 0.78, 0.9},
		fog_density = 0,
		fog_start = 20,
		wind_direction = {1, 0, 0.3},
		wind_strength = 0.3,
		wind_frequency = 0.8,
		wind_gust = 0.5,
	}
}
