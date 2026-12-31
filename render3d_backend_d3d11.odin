// RENDER3D: 3D backend for D3D11. Owns its shaders, buffers and pipeline states. Uses the device, render targets and textures of the karl2d D3D11 backend. Textures are bound to the vertex stage here, which the 2D backend never does.
#+build windows
#+private package
package karl2d

import d3d11 "vendor:directx/d3d11"
import "vendor:directx/d3d_compiler"
import "base:runtime"
import "core:log"
import "core:math"
import "core:strings"
import hm "core:container/handle_map"

R3D_BACKEND_D3D11 :: R3d_Backend_Interface {
	state_type = R3d_D3D11_State,
	init = r3d_d3d11_init,
	shutdown = r3d_d3d11_shutdown,
	create_mesh = r3d_d3d11_create_mesh,
	upload_lights = r3d_d3d11_upload_lights,
	destroy_mesh = r3d_d3d11_destroy_mesh,
	update_mesh_vertices = r3d_d3d11_update_mesh_vertices,
	create_shader = r3d_d3d11_create_shader,
	destroy_shader = r3d_d3d11_destroy_shader,
	set_shader_uniforms = r3d_d3d11_set_shader_uniforms,
	create_instance_buffer = r3d_d3d11_create_instance_buffer,
	update_instance_buffer = r3d_d3d11_update_instance_buffer,
	destroy_instance_buffer = r3d_d3d11_destroy_instance_buffer,
	begin_pass = r3d_d3d11_begin_pass,
	end_pass = r3d_d3d11_end_pass,
	begin_shadow_pass = r3d_d3d11_begin_shadow_pass,
	end_shadow_pass = r3d_d3d11_end_shadow_pass,
	shadow_viewport = r3d_d3d11_shadow_viewport,
	draw = r3d_d3d11_draw,
	read_pixels = r3d_d3d11_read_pixels,
	timer_begin = r3d_d3d11_timer_begin,
	timer_end = r3d_d3d11_timer_end,
	timer_poll = r3d_d3d11_timer_poll,
}

R3D_COMMON_SHADER_D3D11 :: #load("render3d_shaders/r3d_common_d3d11.hlsl")
R3D_MESH_SHADER_D3D11 :: #load("render3d_shaders/r3d_mesh_d3d11.hlsl")

R3d_D3D11_State :: struct {
	using _: R3d_Backend_State,
	rb: ^D3D11_State,
	allocator: runtime.Allocator,
	max_instances: int,

	vertex_shaders: [R3d_Pass]^d3d11.IVertexShader,
	pixel_shaders: [R3d_Pass]^d3d11.IPixelShader,
	input_layout: ^d3d11.IInputLayout,
	rasterizers: [3]^d3d11.IRasterizerState,
	depth_state: ^d3d11.IDepthStencilState,
	depth_state_blend: ^d3d11.IDepthStencilState,
	depth_state_always: ^d3d11.IDepthStencilState, // R3d_Material.depth_always
	blend_states: [R3d_Blend_Mode]^d3d11.IBlendState,
	blend_state_coverage: ^d3d11.IBlendState, // opaque, alpha to coverage
	blend_state_no_color: ^d3d11.IBlendState, // depth only (R3d_Material.depth_only)
	globals_buffer: ^d3d11.IBuffer,
	material_buffer: ^d3d11.IBuffer,
	instance_texture: ^d3d11.ITexture2D,
	instance_view: ^d3d11.IShaderResourceView,
	sampler_point: ^d3d11.ISamplerState,
	sampler_linear: ^d3d11.ISamplerState,
	sampler_nearest: ^d3d11.ISamplerState,
	white_texture: ^d3d11.ITexture2D,
	white_view: ^d3d11.IShaderResourceView,
	light_textures: [3]^d3d11.ITexture2D,
	light_views: [3]^d3d11.IShaderResourceView,
	sampler_shadow: ^d3d11.ISamplerState,
	shadow_texture: ^d3d11.ITexture2D,
	shadow_dsv: ^d3d11.IDepthStencilView,
	shadow_srv: ^d3d11.IShaderResourceView,
	shadow_size: int,

	timer_disjoint: [R3D_TIMER_QUERIES]^d3d11.IQuery,
	timer_start: [R3D_TIMER_QUERIES]^d3d11.IQuery,
	timer_end: [R3D_TIMER_QUERIES]^d3d11.IQuery,
	timer: R3d_Timer_Ring,
}

r3d_d3d11_compile :: proc(source: []byte, entry: cstring, target: cstring) -> ^d3d11.IBlob {
	blob: ^d3d11.IBlob
	errors: ^d3d11.IBlob
	hr := d3d_compiler.Compile(raw_data(source), len(source), nil, nil, nil, entry, target, 0, 0, &blob, &errors)

	if errors != nil {
		log.errorf("3D shader %v failed:\n%v", entry, strings.string_from_ptr((^u8)(errors->GetBufferPointer()), int(errors->GetBufferSize())))
		errors->Release()
	}

	if hr < 0 || blob == nil {
		return nil
	}

	return blob
}

// The shared prelude followed by a shader text
r3d_d3d11_source :: proc(shader: []byte, instance_texels: int = 0) -> []byte {
	// a custom shader of a smaller instance size: the prelude takes INSTANCE_TEXELS from this line (R3d_Shader_Source.instance_texels)
	define: []byte
	if instance_texels != 0 {
		define = transmute([]byte)strings.concatenate({"#define INSTANCE_TEXELS ", string([]byte{byte('0' + instance_texels)}), "\n"}, context.temp_allocator)
	}

	source := make([]byte, len(define) + len(R3D_COMMON_SHADER_D3D11) + len(shader), context.temp_allocator)
	copy(source, define)
	copy(source[len(define):], R3D_COMMON_SHADER_D3D11)
	copy(source[len(define) + len(R3D_COMMON_SHADER_D3D11):], shader)
	return source
}

r3d_d3d11_create_shader :: proc(s: ^R3d_D3D11_State, source: R3d_Shader_Source) -> (R3d_Backend_Shader, bool) {
	if len(source.hlsl) == 0 {
		log.error("This 3D backend compiles HLSL: R3d_Shader_Source.hlsl is empty")
		return {}, false
	}

	text := r3d_d3d11_source(transmute([]byte)source.hlsl, source.instance_texels)
	vs_blob := r3d_d3d11_compile(text, "vs_main", "vs_5_0")
	ps_blob := r3d_d3d11_compile(text, "ps_main", "ps_5_0")
	defer if vs_blob != nil { vs_blob->Release() }
	defer if ps_blob != nil { ps_blob->Release() }

	if vs_blob == nil || ps_blob == nil {
		log.error("The custom 3D shader failed to build")
		return {}, false
	}

	vertex: ^d3d11.IVertexShader
	pixel: ^d3d11.IPixelShader

	if !d3d11_check(s.rb, s.rb.device->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nil, &vertex)) {
		return {}, false
	}

	if !d3d11_check(s.rb, s.rb.device->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nil, &pixel)) {
		vertex->Release()
		return {}, false
	}

	return {vertex = rawptr(vertex), pixel = rawptr(pixel), instance_texels = source.instance_texels}, true
}

r3d_d3d11_destroy_shader :: proc(s: ^R3d_D3D11_State, shader: R3d_Backend_Shader) {
	if shader.vertex != nil { (^d3d11.IVertexShader)(shader.vertex)->Release() }
	if shader.pixel != nil { (^d3d11.IPixelShader)(shader.pixel)->Release() }
}

r3d_d3d11_init :: proc(s: ^R3d_D3D11_State, rb_state: ^Render_Backend_State, max_instances: int, allocator: runtime.Allocator) -> bool {
	s.rb = (^D3D11_State)(rb_state)
	s.allocator = allocator
	s.max_instances = max_instances
	device := s.rb.device

	passes := [R3d_Pass]struct{ vs: cstring, ps: cstring} {
		.Main = {"vs_main", "ps_main"},
		.Outline = {"vs_outline", "ps_outline"},
		.Shadow = {"vs_main", "ps_shadow"},
	}

	layout_blob: ^d3d11.IBlob

	builtin := r3d_d3d11_source(R3D_MESH_SHADER_D3D11)

	for pass in R3d_Pass {
		vs_blob := r3d_d3d11_compile(builtin, passes[pass].vs, "vs_5_0")
		ps_blob := r3d_d3d11_compile(builtin, passes[pass].ps, "ps_5_0")

		if vs_blob == nil || ps_blob == nil {
			return false
		}

		if !d3d11_check(s.rb, device->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nil, &s.vertex_shaders[pass])) {
			return false
		}

		if !d3d11_check(s.rb, device->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nil, &s.pixel_shaders[pass])) {
			return false
		}

		ps_blob->Release()

		if pass == .Main {
			layout_blob = vs_blob
		} else {
			vs_blob->Release()
		}
	}

	elements := [?]d3d11.INPUT_ELEMENT_DESC {
		{SemanticName = "POSITION", Format = .R32G32B32_FLOAT, AlignedByteOffset = 0, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "NORMAL", Format = .R32G32B32_FLOAT, AlignedByteOffset = 12, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 0, Format = .R32G32_FLOAT, AlignedByteOffset = 24, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "COLOR", Format = .R8G8B8A8_UNORM, AlignedByteOffset = 32, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "BLENDINDICES", Format = .R8G8B8A8_UINT, AlignedByteOffset = 36, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "BLENDWEIGHT", Format = .R8G8B8A8_UNORM, AlignedByteOffset = 40, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 1, Format = .R8G8B8A8_SNORM, AlignedByteOffset = 44, InputSlotClass = .VERTEX_DATA},
	}

	ok := d3d11_check(s.rb, device->CreateInputLayout(&elements[0], len(elements), layout_blob->GetBufferPointer(), layout_blob->GetBufferSize(), &s.input_layout))
	layout_blob->Release()

	if !ok {
		return false
	}

	for cull, i in ([3]d3d11.CULL_MODE{.BACK, .FRONT, .NONE}) {
		desc := d3d11.RASTERIZER_DESC {
			FillMode = .SOLID,
			CullMode = cull,
			FrontCounterClockwise = true,
			DepthClipEnable = true,
			MultisampleEnable = d3d11.BOOL(s.rb.anti_alias),
		}

		if !d3d11_check(s.rb, device->CreateRasterizerState(&desc, &s.rasterizers[i])) {
			return false
		}
	}

	depth_desc := d3d11.DEPTH_STENCIL_DESC {
		DepthEnable = true,
		DepthWriteMask = .ALL,
		DepthFunc = .GREATER_EQUAL,
	}

	if !d3d11_check(s.rb, device->CreateDepthStencilState(&depth_desc, &s.depth_state)) {
		return false
	}

	depth_blend_desc := depth_desc
	depth_blend_desc.DepthWriteMask = .ZERO

	if !d3d11_check(s.rb, device->CreateDepthStencilState(&depth_blend_desc, &s.depth_state_blend)) {
		return false
	}

	depth_always_desc := depth_desc
	depth_always_desc.DepthFunc = .ALWAYS

	if !d3d11_check(s.rb, device->CreateDepthStencilState(&depth_always_desc, &s.depth_state_always)) {
		return false
	}

	// colour source and destination, then alpha source and destination
	blend_factors := [R3d_Blend_Mode][4]d3d11.BLEND {
		.Alpha = {.SRC_ALPHA, .INV_SRC_ALPHA, .ZERO, .ONE},
		.Premultiplied = {.ONE, .INV_SRC_ALPHA, .ZERO, .ONE},
		.Additive = {.SRC_ALPHA, .ONE, .ZERO, .ONE},
		.Premultiplied_Coverage = {.ONE, .INV_SRC_ALPHA, .ONE, .INV_SRC_ALPHA},
	}

	for factors, mode in blend_factors {
		blend_desc := d3d11.BLEND_DESC {
			RenderTarget = {
				0 = {
					BlendEnable = true,
					SrcBlend = factors[0],
					DestBlend = factors[1],
					BlendOp = .ADD,
					SrcBlendAlpha = factors[2],
					DestBlendAlpha = factors[3],
					BlendOpAlpha = .ADD,
					RenderTargetWriteMask = u8(transmute(u32)d3d11.COLOR_WRITE_ENABLE_ALL),
				},
			},
		}

		if !d3d11_check(s.rb, device->CreateBlendState(&blend_desc, &s.blend_states[mode])) {
			return false
		}
	}

	coverage_desc := d3d11.BLEND_DESC {
		AlphaToCoverageEnable = true,
		RenderTarget = {0 = {RenderTargetWriteMask = u8(transmute(u32)d3d11.COLOR_WRITE_ENABLE_ALL)}},
	}

	if !d3d11_check(s.rb, device->CreateBlendState(&coverage_desc, &s.blend_state_coverage)) {
		return false
	}

	no_color_desc := d3d11.BLEND_DESC {
		RenderTarget = {0 = {RenderTargetWriteMask = 0}},
	}

	if !d3d11_check(s.rb, device->CreateBlendState(&no_color_desc, &s.blend_state_no_color)) {
		return false
	}

	globals_desc := d3d11.BUFFER_DESC {
		ByteWidth = u32(size_of(R3d_Globals)),
		Usage = .DYNAMIC,
		BindFlags = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}

	if !d3d11_check(s.rb, device->CreateBuffer(&globals_desc, nil, &s.globals_buffer)) {
		return false
	}

	material_desc := d3d11.BUFFER_DESC {
		ByteWidth = u32(size_of(R3d_Material_Constants)),
		Usage = .DYNAMIC,
		BindFlags = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}

	if !d3d11_check(s.rb, device->CreateBuffer(&material_desc, nil, &s.material_buffer)) {
		return false
	}

	rows := (max_instances + R3D_INSTANCES_PER_ROW - 1) / R3D_INSTANCES_PER_ROW
	instance_desc := d3d11.TEXTURE2D_DESC {
		Width = R3D_INSTANCE_ROW_TEXELS,
		Height = u32(rows),
		MipLevels = 1,
		ArraySize = 1,
		Format = .R32G32B32A32_FLOAT,
		SampleDesc = {Count = 1},
		Usage = .DYNAMIC,
		BindFlags = {.SHADER_RESOURCE},
		CPUAccessFlags = {.WRITE},
	}

	if !d3d11_check(s.rb, device->CreateTexture2D(&instance_desc, nil, &s.instance_texture)) {
		return false
	}

	if !d3d11_check(s.rb, device->CreateShaderResourceView(s.instance_texture, nil, &s.instance_view)) {
		return false
	}

	white_pixel := [4]u8{255, 255, 255, 255}
	white_desc := d3d11.TEXTURE2D_DESC {
		Width = 1,
		Height = 1,
		MipLevels = 1,
		ArraySize = 1,
		Format = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage = .IMMUTABLE,
		BindFlags = {.SHADER_RESOURCE},
	}
	white_data := d3d11.SUBRESOURCE_DATA {
		pSysMem = &white_pixel[0],
		SysMemPitch = 4,
	}

	if !d3d11_check(s.rb, device->CreateTexture2D(&white_desc, &white_data, &s.white_texture)) {
		return false
	}

	if !d3d11_check(s.rb, device->CreateShaderResourceView(s.white_texture, nil, &s.white_view)) {
		return false
	}

	light_desc := d3d11.TEXTURE2D_DESC {
		Width = R3D_DATA_TEXTURE_WIDTH,
		Height = R3D_DATA_TEXTURE_HEIGHT,
		MipLevels = 1,
		ArraySize = 1,
		Format = .R32G32B32A32_FLOAT,
		SampleDesc = {Count = 1},
		Usage = .DYNAMIC,
		BindFlags = {.SHADER_RESOURCE},
		CPUAccessFlags = {.WRITE},
	}

	for i in 0 ..< 3 {
		if !d3d11_check(s.rb, device->CreateTexture2D(&light_desc, nil, &s.light_textures[i])) {
			return false
		}

		if !d3d11_check(s.rb, device->CreateShaderResourceView(s.light_textures[i], nil, &s.light_views[i])) {
			return false
		}
	}

	point_desc := d3d11.SAMPLER_DESC {
		Filter = .MIN_MAG_MIP_POINT,
		AddressU = .CLAMP,
		AddressV = .CLAMP,
		AddressW = .CLAMP,
		ComparisonFunc = .NEVER,
		MaxLOD = d3d11.FLOAT32_MAX,
	}

	if !d3d11_check(s.rb, device->CreateSamplerState(&point_desc, &s.sampler_point)) {
		return false
	}

	linear_desc := point_desc
	linear_desc.Filter = .MIN_MAG_MIP_LINEAR
	linear_desc.AddressU = .WRAP
	linear_desc.AddressV = .WRAP

	if !d3d11_check(s.rb, device->CreateSamplerState(&linear_desc, &s.sampler_linear)) {
		return false
	}

	nearest_desc := point_desc
	nearest_desc.AddressU = .WRAP
	nearest_desc.AddressV = .WRAP

	if !d3d11_check(s.rb, device->CreateSamplerState(&nearest_desc, &s.sampler_nearest)) {
		return false
	}

	shadow_desc := point_desc
	shadow_desc.Filter = .COMPARISON_MIN_MAG_LINEAR_MIP_POINT
	shadow_desc.ComparisonFunc = .GREATER_EQUAL

	if !d3d11_check(s.rb, device->CreateSamplerState(&shadow_desc, &s.sampler_shadow)) {
		return false
	}

	return r3d_d3d11_shadow_resize(s, 1)
}

r3d_d3d11_shadow_release :: proc(s: ^R3d_D3D11_State) {
	if s.shadow_srv != nil { s.shadow_srv->Release() }
	if s.shadow_dsv != nil { s.shadow_dsv->Release() }
	if s.shadow_texture != nil { s.shadow_texture->Release() }
	s.shadow_srv, s.shadow_dsv, s.shadow_texture = nil, nil, nil
	s.shadow_size = 0
}

r3d_d3d11_shadow_resize :: proc(s: ^R3d_D3D11_State, size: int) -> bool {
	r3d_d3d11_shadow_release(s)
	device := s.rb.device
	desc := d3d11.TEXTURE2D_DESC {
		Width = u32(size),
		Height = u32(size),
		MipLevels = 1,
		ArraySize = 1,
		Format = .R32_TYPELESS,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.DEPTH_STENCIL, .SHADER_RESOURCE},
	}

	if !d3d11_check(s.rb, device->CreateTexture2D(&desc, nil, &s.shadow_texture)) {
		return false
	}

	dsv_desc := d3d11.DEPTH_STENCIL_VIEW_DESC {
		Format = .D32_FLOAT,
		ViewDimension = .TEXTURE2D,
	}

	if !d3d11_check(s.rb, device->CreateDepthStencilView(s.shadow_texture, &dsv_desc, &s.shadow_dsv)) {
		return false
	}

	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC {
		Format = .R32_FLOAT,
		ViewDimension = .TEXTURE2D,
		Texture2D = {MipLevels = 1},
	}

	if !d3d11_check(s.rb, device->CreateShaderResourceView(s.shadow_texture, &srv_desc, &s.shadow_srv)) {
		return false
	}

	s.shadow_size = size
	return true
}

r3d_d3d11_begin_shadow_pass :: proc(s: ^R3d_D3D11_State, size: int, globals: ^R3d_Globals) -> bool {
	if size != s.shadow_size && !r3d_d3d11_shadow_resize(s, size) {
		return false
	}

	dc := s.rb.device_context
	no_view: ^d3d11.IShaderResourceView
	dc->PSSetShaderResources(10, 1, &no_view)
	dc->OMSetRenderTargets(0, nil, s.shadow_dsv)
	dc->ClearDepthStencilView(s.shadow_dsv, {.DEPTH}, 0, 0)
	viewport := d3d11.VIEWPORT {0, 0, f32(size), f32(size), 0, 1}
	dc->RSSetViewports(1, &viewport)
	r3d_d3d11_bind_frame(s, globals)
	return true
}

r3d_d3d11_end_shadow_pass :: proc(s: ^R3d_D3D11_State) {
	r3d_d3d11_end_pass(s)
}

r3d_d3d11_shutdown :: proc(s: ^R3d_D3D11_State) {
	for pass in R3d_Pass {
		if s.vertex_shaders[pass] != nil { s.vertex_shaders[pass]->Release() }
		if s.pixel_shaders[pass] != nil { s.pixel_shaders[pass]->Release() }
	}

	for rasterizer in s.rasterizers {
		if rasterizer != nil { rasterizer->Release() }
	}

	if s.input_layout != nil { s.input_layout->Release() }
	if s.depth_state != nil { s.depth_state->Release() }
	if s.depth_state_blend != nil { s.depth_state_blend->Release() }
	if s.depth_state_always != nil { s.depth_state_always->Release() }
	for state in s.blend_states {
		if state != nil { state->Release() }
	}
	if s.blend_state_coverage != nil { s.blend_state_coverage->Release() }
	if s.blend_state_no_color != nil { s.blend_state_no_color->Release() }
	if s.globals_buffer != nil { s.globals_buffer->Release() }
	if s.material_buffer != nil { s.material_buffer->Release() }
	if s.instance_view != nil { s.instance_view->Release() }
	if s.instance_texture != nil { s.instance_texture->Release() }
	for i in 0 ..< 3 {
		if s.light_views[i] != nil { s.light_views[i]->Release() }
		if s.light_textures[i] != nil { s.light_textures[i]->Release() }
	}

	if s.white_view != nil { s.white_view->Release() }
	if s.white_texture != nil { s.white_texture->Release() }
	if s.sampler_point != nil { s.sampler_point->Release() }
	if s.sampler_linear != nil { s.sampler_linear->Release() }
	if s.sampler_nearest != nil { s.sampler_nearest->Release() }
	if s.sampler_shadow != nil { s.sampler_shadow->Release() }
	r3d_d3d11_shadow_release(s)

	for i in 0 ..< R3D_TIMER_QUERIES {
		if s.timer_disjoint[i] != nil { s.timer_disjoint[i]->Release() }
		if s.timer_start[i] != nil { s.timer_start[i]->Release() }
		if s.timer_end[i] != nil { s.timer_end[i]->Release() }
	}
}

r3d_d3d11_create_mesh :: proc(s: ^R3d_D3D11_State, vertices: []R3d_Vertex, indices: []u32) -> (R3d_Backend_Mesh, bool) {
	vertex_desc := d3d11.BUFFER_DESC {
		ByteWidth = u32(len(vertices) * size_of(R3d_Vertex)),
		Usage = .DEFAULT,
		BindFlags = {.VERTEX_BUFFER},
	}
	vertex_data := d3d11.SUBRESOURCE_DATA {pSysMem = raw_data(vertices)}
	vertex_buffer: ^d3d11.IBuffer

	if !d3d11_check(s.rb, s.rb.device->CreateBuffer(&vertex_desc, &vertex_data, &vertex_buffer)) {
		return {}, false
	}

	index_desc := d3d11.BUFFER_DESC {
		ByteWidth = u32(len(indices) * size_of(u32)),
		Usage = .IMMUTABLE,
		BindFlags = {.INDEX_BUFFER},
	}
	index_data := d3d11.SUBRESOURCE_DATA {pSysMem = raw_data(indices)}
	index_buffer: ^d3d11.IBuffer

	if !d3d11_check(s.rb, s.rb.device->CreateBuffer(&index_desc, &index_data, &index_buffer)) {
		vertex_buffer->Release()
		return {}, false
	}

	return {
		vertex_buffer = vertex_buffer,
		index_buffer = index_buffer,
		vertex_count = len(vertices),
		index_count = len(indices),
	}, true
}

r3d_d3d11_update_mesh_vertices :: proc(s: ^R3d_D3D11_State, mesh: R3d_Backend_Mesh, first: int, vertices: []R3d_Vertex) {
	box := d3d11.BOX {
		left = u32(first * size_of(R3d_Vertex)),
		top = 0,
		front = 0,
		right = u32((first + len(vertices)) * size_of(R3d_Vertex)),
		bottom = 1,
		back = 1,
	}
	s.rb.device_context->UpdateSubresource((^d3d11.IResource)(mesh.vertex_buffer), 0, &box, raw_data(vertices), 0, 0)
}

r3d_d3d11_destroy_mesh :: proc(s: ^R3d_D3D11_State, mesh: R3d_Backend_Mesh) {
	(^d3d11.IBuffer)(mesh.vertex_buffer)->Release()
	(^d3d11.IBuffer)(mesh.index_buffer)->Release()
}

r3d_d3d11_upload :: proc(s: ^R3d_D3D11_State, buffer: ^d3d11.IBuffer, data: rawptr, size: int) {
	mapped: d3d11.MAPPED_SUBRESOURCE

	if d3d11_check(s.rb, s.rb.device_context->Map(buffer, 0, .WRITE_DISCARD, {}, &mapped)) {
		runtime.mem_copy(mapped.pData, data, size)
		s.rb.device_context->Unmap(buffer, 0)
	}
}

r3d_d3d11_upload_lights :: proc(s: ^R3d_D3D11_State, textures: ^R3d_Light_Textures) {
	dc := s.rb.device_context
	sources := [3]^R3d_Data_Texture{&textures.lights, &textures.grid, &textures.indices}

	for source, i in sources {
		mapped: d3d11.MAPPED_SUBRESOURCE

		if !d3d11_check(s.rb, dc->Map(s.light_textures[i], 0, .WRITE_DISCARD, {}, &mapped)) {
			continue
		}

		row_bytes := R3D_DATA_TEXTURE_WIDTH * size_of([4]f32)

		for row in 0 ..< R3D_DATA_TEXTURE_HEIGHT {
			dst := rawptr(uintptr(mapped.pData) + uintptr(row) * uintptr(mapped.RowPitch))
			runtime.mem_copy(dst, &source[row * R3D_DATA_TEXTURE_WIDTH], row_bytes)
		}

		dc->Unmap(s.light_textures[i], 0)
	}
}

r3d_d3d11_begin_pass :: proc(s: ^R3d_D3D11_State, target: Render_Target_Handle, width, height: int, globals: ^R3d_Globals) {
	dc := s.rb.device_context

	rtv := s.rb.framebuffer_view
	dsv := s.rb.depth_buffer_view
	w, h := s.rb.width, s.rb.height

	if rt := hm.get(&s.rb.render_targets, target); rt != nil {
		rtv, dsv = rt.render_target_view, rt.depth_buffer_view
		w, h = rt.width, rt.height
	}

	dc->OMSetRenderTargets(1, &rtv, dsv)

	viewport := d3d11.VIEWPORT {0, 0, f32(w), f32(h), 0, 1}
	dc->RSSetViewports(1, &viewport)
	r3d_d3d11_bind_frame(s, globals)
	dc->PSSetShaderResources(10, 1, &s.shadow_srv)
	dc->PSSetSamplers(3, 1, &s.sampler_shadow)
}

r3d_d3d11_bind_frame :: proc(s: ^R3d_D3D11_State, globals: ^R3d_Globals) {
	dc := s.rb.device_context
	dc->IASetPrimitiveTopology(.TRIANGLELIST)
	dc->IASetInputLayout(s.input_layout)
	dc->OMSetDepthStencilState(s.depth_state, 0)
	dc->OMSetBlendState(nil, nil, ~u32(0))

	r3d_d3d11_upload(s, s.globals_buffer, globals, size_of(R3d_Globals))

	dc->VSSetConstantBuffers(0, 1, &s.globals_buffer)
	dc->PSSetConstantBuffers(0, 1, &s.globals_buffer)
	dc->VSSetConstantBuffers(1, 1, &s.material_buffer)
	dc->PSSetConstantBuffers(1, 1, &s.material_buffer)
	dc->VSSetShaderResources(0, 1, &s.instance_view)
	dc->PSSetShaderResources(3, 3, &s.light_views[0])
	dc->VSSetSamplers(0, 1, &s.sampler_point)
	dc->PSSetSamplers(1, 1, &s.sampler_linear)
	dc->PSSetSamplers(2, 1, &s.sampler_nearest)
}

r3d_d3d11_end_pass :: proc(s: ^R3d_D3D11_State) {
	dc := s.rb.device_context
	no_views := [10]^d3d11.IShaderResourceView{}
	dc->VSSetShaderResources(0, 3, &no_views[0])
	dc->VSSetShaderResources(6, 4, &no_views[0])
	dc->VSSetShaderResources(11, 1, &no_views[0])
	dc->PSSetShaderResources(1, 10, &no_views[0])
	dc->PSSetShaderResources(11, 1, &no_views[0])
	dc->OMSetRenderTargets(0, nil, nil)
	d3d11_log_messages(s.rb)
}

r3d_d3d11_native_view :: proc(s: ^R3d_D3D11_State, texture: Render_Backend_Texture) -> ^d3d11.IShaderResourceView {
	if tex := hm.get(&s.rb.textures, texture); tex != nil {
		return tex.view
	}

	return s.white_view
}

r3d_d3d11_create_instance_buffer :: proc(s: ^R3d_D3D11_State, capacity: int, instance_texels: int) -> (R3d_Backend_Instance_Buffer, bool) {
	per_row := R3D_INSTANCE_ROW_TEXELS / instance_texels
	rows := (capacity + per_row - 1) / per_row
	desc := d3d11.TEXTURE2D_DESC {
		Width = R3D_INSTANCE_ROW_TEXELS,
		Height = u32(rows),
		MipLevels = 1,
		ArraySize = 1,
		Format = .R32G32B32A32_FLOAT,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.SHADER_RESOURCE},
	}
	texture: ^d3d11.ITexture2D

	if !d3d11_check(s.rb, s.rb.device->CreateTexture2D(&desc, nil, &texture)) {
		return {}, false
	}

	view: ^d3d11.IShaderResourceView

	if !d3d11_check(s.rb, s.rb.device->CreateShaderResourceView(texture, nil, &view)) {
		texture->Release()
		return {}, false
	}

	return {texture = texture, view = view, capacity = capacity, instance_texels = instance_texels}, true
}

r3d_d3d11_update_instance_buffer :: proc(s: ^R3d_D3D11_State, buffer: R3d_Backend_Instance_Buffer, first: int, data: rawptr, count: int) {
	pieces, piece_count := r3d_instance_pieces(first, count, buffer.instance_texels)
	row_pitch := u32((R3D_INSTANCE_ROW_TEXELS / buffer.instance_texels) * buffer.instance_texels * 16)

	for piece in pieces[:piece_count] {
		box := d3d11.BOX {
			left = u32(piece.x),
			top = u32(piece.y),
			front = 0,
			right = u32(piece.x + piece.width),
			bottom = u32(piece.y + piece.height),
			back = 1,
		}
		s.rb.device_context->UpdateSubresource((^d3d11.IResource)(buffer.texture), 0, &box, rawptr(uintptr(data) + uintptr(piece.offset)), row_pitch, 0)
	}
}

r3d_d3d11_destroy_instance_buffer :: proc(s: ^R3d_D3D11_State, buffer: R3d_Backend_Instance_Buffer) {
	if buffer.view != nil {
		(^d3d11.IShaderResourceView)(buffer.view)->Release()
	}

	if buffer.texture != nil {
		(^d3d11.ITexture2D)(buffer.texture)->Release()
	}
}

r3d_d3d11_upload_instances :: proc(s: ^R3d_D3D11_State, instances: rawptr, count, texels, per_row: int) -> bool {
	dc := s.rb.device_context
	mapped: d3d11.MAPPED_SUBRESOURCE

	if !d3d11_check(s.rb, dc->Map(s.instance_texture, 0, .WRITE_DISCARD, {}, &mapped)) {
		return false
	}

	remaining := count
	row := 0

	for remaining > 0 {
		in_row := min(remaining, per_row)
		dst := rawptr(uintptr(mapped.pData) + uintptr(row) * uintptr(mapped.RowPitch))
		src := rawptr(uintptr(instances) + uintptr(row * per_row * texels * 16))
		runtime.mem_copy(dst, src, in_row * texels * 16)
		remaining -= in_row
		row += 1
	}

	dc->Unmap(s.instance_texture, 0)
	dc->VSSetShaderResources(0, 1, &s.instance_view)
	return true
}

r3d_d3d11_draw :: proc(
	s: ^R3d_D3D11_State,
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
	dc := s.rb.device_context
	count := min(count_in, buffer.capacity if buffer.capacity > 0 else s.max_instances)
	texels := shader.instance_texels if shader.instance_texels != 0 else R3D_INSTANCE_TEXELS
	per_row := R3D_INSTANCE_ROW_TEXELS / texels

	r3d_d3d11_upload(s, s.material_buffer, material, size_of(R3d_Material_Constants))

	if buffer.capacity > 0 {
		view := (^d3d11.IShaderResourceView)(buffer.view)
		dc->VSSetShaderResources(0, 1, &view)
	} else if !r3d_d3d11_upload_instances(s, instances, count, texels, per_row) {
		return
	}

	views := [2]^d3d11.IShaderResourceView {
		r3d_d3d11_native_view(s, albedo),
		r3d_d3d11_native_view(s, ramp),
	}
	dc->PSSetShaderResources(1, 2, &views[0])
	dc->VSSetShaderResources(1, 2, &views[0])
	map_views := [4]^d3d11.IShaderResourceView {
		r3d_d3d11_native_view(s, maps.normal),
		r3d_d3d11_native_view(s, maps.emissive),
		r3d_d3d11_native_view(s, maps.occlusion),
		r3d_d3d11_native_view(s, maps.metal),
	}
	dc->PSSetShaderResources(6, 4, &map_views[0])
	dc->VSSetShaderResources(6, 4, &map_views[0])
	user_view := r3d_d3d11_native_view(s, maps.user)
	dc->PSSetShaderResources(11, 1, &user_view)
	dc->VSSetShaderResources(11, 1, &user_view)

	pass_rasterizers := [R3d_Pass]int{.Main = 0, .Outline = 1, .Shadow = 2}
	rasterizer_index := pass_rasterizers[pass]
	blended := pass == .Main && material.pipeline.y > 0.5

	if blended {
		dc->OMSetDepthStencilState(s.depth_state_blend, 0)
		mode := R3d_Blend_Mode(clamp(int(material.pipeline.y + 0.5) - 1, 0, len(R3d_Blend_Mode) - 1))
		dc->OMSetBlendState(s.blend_states[mode], nil, ~u32(0))
	} else {
		// pipeline.w: 1 alpha to coverage, 2 depth only, 3 depth test always
		dc->OMSetDepthStencilState(s.depth_state_always if pass == .Main && material.pipeline.w > 2.5 else s.depth_state, 0)
		opaque_state: ^d3d11.IBlendState = nil
		if pass == .Main && material.pipeline.w > 1.5 && material.pipeline.w < 2.5 {
			opaque_state = s.blend_state_no_color
		} else if pass == .Main && material.pipeline.w > 0.5 && material.pipeline.w < 1.5 {
			opaque_state = s.blend_state_coverage
		}
		dc->OMSetBlendState(opaque_state, nil, ~u32(0))
	}

	if pass == .Main && material.pipeline.x > 0.5 {
		rasterizer_index = 2
	}

	dc->RSSetState(s.rasterizers[rasterizer_index])
	if shader.vertex != nil {
		dc->VSSetShader((^d3d11.IVertexShader)(shader.vertex), nil, 0)
		dc->PSSetShader((^d3d11.IPixelShader)(shader.pixel), nil, 0)
	} else {
		dc->VSSetShader(s.vertex_shaders[pass], nil, 0)
		dc->PSSetShader(s.pixel_shaders[pass], nil, 0)
	}

	stride := u32(size_of(R3d_Vertex))
	offset: u32
	vertex_buffer := (^d3d11.IBuffer)(mesh.vertex_buffer)
	dc->IASetVertexBuffers(0, 1, &vertex_buffer, &stride, &offset)
	dc->IASetIndexBuffer((^d3d11.IBuffer)(mesh.index_buffer), .R32_UINT, 0)
	dc->DrawIndexedInstanced(u32(mesh.index_count), u32(count), 0, 0, 0)
}

r3d_d3d11_read_pixels :: proc(s: ^R3d_D3D11_State, target: Render_Target_Handle, width, height: int, format: Pixel_Format, out_rgba8: []u8, out_float: []f32) -> bool {
	dc := s.rb.device_context
	source: ^d3d11.ITexture2D

	if rt := hm.get(&s.rb.render_targets, target); rt != nil {
		resource: ^d3d11.IResource
		rt.render_target_view->GetResource(&resource)
		source = (^d3d11.ITexture2D)(resource)
	} else {
		source = s.rb.framebuffer
		source->AddRef()
	}

	defer source->Release()

	desc: d3d11.TEXTURE2D_DESC
	source->GetDesc(&desc)

	if desc.SampleDesc.Count > 1 {
		log.error("r3d_read_pixels does not resolve multisampled targets")
		return false
	}

	desc.Usage = .STAGING
	desc.BindFlags = {}
	desc.CPUAccessFlags = {.READ}
	desc.MiscFlags = {}
	staging: ^d3d11.ITexture2D

	if !d3d11_check(s.rb, s.rb.device->CreateTexture2D(&desc, nil, &staging)) {
		return false
	}

	defer staging->Release()

	dc->CopyResource(staging, source)
	mapped: d3d11.MAPPED_SUBRESOURCE

	if !d3d11_check(s.rb, dc->Map(staging, 0, .READ, {}, &mapped)) {
		return false
	}

	defer dc->Unmap(staging, 0)

	for y in 0 ..< min(height, int(desc.Height)) {
		row := rawptr(uintptr(mapped.pData) + uintptr(y) * uintptr(mapped.RowPitch))

		for x in 0 ..< min(width, int(desc.Width)) {
			if out_float != nil {
				if desc.Format != .R32G32B32A32_FLOAT {
					log.errorf("r3d_read_pixels_float: unsupported format %v", desc.Format)
					return false
				}

				copy(out_float[(y * width + x) * 4:][:4], ([^][4]f32)(row)[x][:])
				continue
			}

			out := out_rgba8[(y * width + x) * 4:][:4]

			#partial switch desc.Format {
			case .R32G32B32A32_FLOAT:
				pixel := ([^][4]f32)(row)[x]
				for c in 0 ..< 4 {
					out[c] = u8(math.round(clamp(pixel[c], 0, 1) * 255))
				}
			case .B8G8R8A8_UNORM:
				pixel := ([^][4]u8)(row)[x]
				out[0], out[1], out[2], out[3] = pixel[2], pixel[1], pixel[0], pixel[3]
			case .R8G8B8A8_UNORM:
				pixel := ([^][4]u8)(row)[x]
				out[0], out[1], out[2], out[3] = pixel[0], pixel[1], pixel[2], pixel[3]
			case:
				log.errorf("r3d_read_pixels: unsupported format %v", desc.Format)
				return false
			}
		}
	}

	return true
}

r3d_d3d11_timer_begin :: proc(s: ^R3d_D3D11_State) -> bool {
	if s.timer_disjoint[0] == nil {
		device := s.rb.device
		disjoint_desc := d3d11.QUERY_DESC{Query = .TIMESTAMP_DISJOINT}
		stamp_desc := d3d11.QUERY_DESC{Query = .TIMESTAMP}

		for i in 0 ..< R3D_TIMER_QUERIES {
			if device->CreateQuery(&disjoint_desc, &s.timer_disjoint[i]) < 0 ||
			   device->CreateQuery(&stamp_desc, &s.timer_start[i]) < 0 ||
			   device->CreateQuery(&stamp_desc, &s.timer_end[i]) < 0 {
				return false
			}
		}
	}

	if s.timer.pending[s.timer.next] {
		return false
	}

	dc := s.rb.device_context
	dc->Begin(s.timer_disjoint[s.timer.next])
	dc->End(s.timer_start[s.timer.next])
	return true
}

r3d_d3d11_timer_end :: proc(s: ^R3d_D3D11_State) {
	dc := s.rb.device_context
	dc->End(s.timer_end[s.timer.next])
	dc->End(s.timer_disjoint[s.timer.next])
	s.timer.pending[s.timer.next] = true
	s.timer.next = (s.timer.next + 1) % R3D_TIMER_QUERIES
}

r3d_d3d11_timer_poll :: proc(s: ^R3d_D3D11_State) -> (ms: f32, ok: bool) {
	dc := s.rb.device_context

	for s.timer.pending[s.timer.oldest] {
		i := s.timer.oldest
		disjoint: d3d11.QUERY_DATA_TIMESTAMP_DISJOINT

		if dc->GetData(s.timer_disjoint[i], &disjoint, size_of(disjoint), transmute(u32)d3d11.ASYNC_GETDATA_FLAGS{.DONOTFLUSH}) != 0 {
			break
		}

		start, end: u64
		start_ok := dc->GetData(s.timer_start[i], &start, size_of(start), transmute(u32)d3d11.ASYNC_GETDATA_FLAGS{.DONOTFLUSH}) == 0
		end_ok := dc->GetData(s.timer_end[i], &end, size_of(end), transmute(u32)d3d11.ASYNC_GETDATA_FLAGS{.DONOTFLUSH}) == 0

		if !start_ok || !end_ok {
			break
		}

		if !disjoint.Disjoint && disjoint.Frequency > 0 && end >= start {
			s.timer.last_ms = f32(f64(end - start) * 1000 / f64(disjoint.Frequency))
			s.timer.ready = true
		}

		s.timer.pending[i] = false
		s.timer.oldest = (s.timer.oldest + 1) % R3D_TIMER_QUERIES
	}

	return s.timer.last_ms, s.timer.ready
}

r3d_d3d11_shadow_viewport :: proc(s: ^R3d_D3D11_State, x, y, size: int, globals: ^R3d_Globals) {
	viewport := d3d11.VIEWPORT {f32(x), f32(y), f32(size), f32(size), 0, 1}
	s.rb.device_context->RSSetViewports(1, &viewport)
	r3d_d3d11_bind_frame(s, globals)
}

r3d_d3d11_set_shader_uniforms :: proc(s: ^R3d_D3D11_State, shader: R3d_Backend_Shader, values: [][4]f32) -> bool {
	return false
}
