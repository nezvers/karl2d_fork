// RENDER3D: a custom shader (`r3d_shader_create`) on instanced spheres, one draw call from a persistent instance buffer (`r3d_instance_buffer_create`, written once). The shader text is loaded next to this file, GLSL for GL and WebGL2, HLSL for D3D11. Screenshot mode (-define:R3D_SCREENSHOT=out.png -define:R3D_FRAMES=30) is for comparisons between backends.
package karl2d_custom_shader_example

import k2 "../.."
import "core:fmt"
import "core:math"

SCREENSHOT :: #config(R3D_SCREENSHOT, "")
FRAMES :: #config(R3D_FRAMES, 0)

GLSL :: #load("custom.glsl", string)
HLSL :: #load("custom.hlsl", string)

ground: k2.R3d_Mesh
sphere: k2.R3d_Mesh
ground_material: k2.R3d_Material
band_material: k2.R3d_Material
sphere_buffer: k2.R3d_Instance_Buffer

frame: int

init :: proc() {
	k2.init(1280, 720, "3D custom shader", options = {depth_test = true})
	ensure(k2.r3d_init())

	data := k2.r3d_mesh_data_plane({40, 40})
	ground, _ = k2.r3d_mesh_create_from_data(data)
	k2.r3d_mesh_data_destroy(&data)

	data = k2.r3d_mesh_data_sphere(1, 24, 32)
	sphere, _ = k2.r3d_mesh_create_from_data(data)
	k2.r3d_mesh_data_destroy(&data)

	ground_material = k2.r3d_material_default()
	ground_material.tint = {0.45, 0.6, 0.4, 1}
	ground_material.rim_color = {}

	shader, ok := k2.r3d_shader_create({glsl = GLSL, hlsl = HLSL})
	ensure(ok)
	band_material = k2.r3d_material_default()
	band_material.shader = shader
	band_material.user[0] = {0.95, 0.35, 0.25, 1}
	band_material.user[1] = {0.2, 0.45, 0.95, 1}

	spheres: [49]k2.R3d_Instance
	for i in 0 ..< len(spheres) {
		x := f32(i % 7) - 3
		z := f32(i / 7) - 3
		spheres[i] = k2.r3d_instance({x * 2.2, 1.1, z * 2.2})
		spheres[i].params[2] = {f32(i) * 0.5, 0, 0, 0}
	}
	sphere_buffer, ok = k2.r3d_instance_buffer_create(len(spheres))
	ensure(ok)
	k2.r3d_instance_buffer_update(sphere_buffer, 20, &spheres[20], len(spheres) - 20)
	k2.r3d_instance_buffer_update(sphere_buffer, 0, &spheres[0], 20)
}

step :: proc() -> bool {
	if !k2.update() {
		return false
	}

	t := f32(k2.get_time())
	if SCREENSHOT != "" {
		t = f32(FRAMES - 1) / 60
	}

	k2.clear({182, 205, 232, 255})

	camera := k2.R3d_Camera {
		position = {math.cos(t * 0.2) * 14, 7, math.sin(t * 0.2) * 14},
		target = {0, 1.5, 0},
		fov_y_degrees = 55,
		near = 0.1,
	}

	environment := k2.r3d_environment_default()
	environment.time_override = t

	k2.r3d_begin_scene(camera, environment)
	k2.r3d_draw_one(ground, ground_material, 1)

	k2.r3d_draw_buffer(sphere, band_material, sphere_buffer, 49)
	k2.r3d_end_scene()

	stats := k2.r3d_stats()
	k2.set_z(1)
	if SCREENSHOT == "" {
		k2.draw_text(fmt.tprintf("custom shader: %v draw calls, %v instances   %.1f ms", stats.draw_calls, stats.instances, k2.get_frame_time() * 1000), {12, 10}, 20, k2.BLACK)
	}
	k2.r3d_reset_stats()
	k2.set_z(0)

	frame += 1

	if SCREENSHOT != "" && frame == FRAMES {
		pixels, width, height, ok := k2.r3d_read_pixels({})
		ensure(ok)
		if save_screenshot(SCREENSHOT, pixels, width, height) {
			return false
		}
	}

	k2.present()
	free_all(context.temp_allocator)
	return true
}

shutdown :: proc() {
	k2.r3d_shutdown()
	k2.shutdown()
}

main :: proc() {
	init()
	for step() {}
	shutdown()
}
