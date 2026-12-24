// RENDER3D: material surface features: emissive color and map, occlusion map, metal and roughness, alpha blending (alpha, premultiplied and additive panes of one glass) and double sided parts. Screenshot mode (-define:R3D_SCREENSHOT=out.png -define:R3D_FRAMES=30) is for comparisons between backends.
package karl2d_surface_example

import k2 "../.."
import "core:fmt"
import "core:math/linalg"

SCREENSHOT :: #config(R3D_SCREENSHOT, "")
FRAMES :: #config(R3D_FRAMES, 0)

ground: k2.R3d_Mesh
sphere: k2.R3d_Mesh
plane: k2.R3d_Mesh
ground_material: k2.R3d_Material
glow_material: k2.R3d_Material
metal_material: k2.R3d_Material
glass_material: k2.R3d_Material
premultiplied_material: k2.R3d_Material
additive_material: k2.R3d_Material
back_material: k2.R3d_Material

frame: int

stripes :: proc(on: [4]u8, off: [4]u8, horizontal: bool) -> k2.Texture {
	pixels: [16 * 16 * 4]u8

	for y in 0 ..< 16 {
		for x in 0 ..< 16 {
			lit := ((y if horizontal else x) / 4) % 2 == 0
			color := on if lit else off
			copy(pixels[(y * 16 + x) * 4:][:4], color[:])
		}
	}

	texture := k2.create_texture(16, 16, .RGBA_8_Norm)
	k2.update_texture(texture, pixels[:], {0, 0, 16, 16})
	return texture
}

init :: proc() {
	k2.init(1280, 720, "3D surface", options = {depth_test = true})
	ensure(k2.r3d_init())

	data := k2.r3d_mesh_data_plane({30, 30})
	ground, _ = k2.r3d_mesh_create_from_data(data)
	k2.r3d_mesh_data_destroy(&data)

	data = k2.r3d_mesh_data_sphere(1, 32, 48)
	sphere, _ = k2.r3d_mesh_create_from_data(data)
	k2.r3d_mesh_data_destroy(&data)

	data = k2.r3d_mesh_data_plane({2.4, 2.4})
	plane, _ = k2.r3d_mesh_create_from_data(data)
	k2.r3d_mesh_data_destroy(&data)

	ground_material = k2.r3d_material_default()
	ground_material.tint = {0.55, 0.57, 0.6, 1}
	ground_material.rim_color = {}

	glow_material = k2.r3d_material_default()
	glow_material.tint = {0.3, 0.3, 0.3, 1}
	glow_material.rim_color = {}
	glow_material.emissive = {0.4, 1, 0.6}
	glow_material.emissive_map = stripes({255, 255, 255, 255}, {20, 20, 20, 255}, false)
	glow_material.occlusion_map = stripes({255, 255, 255, 255}, {40, 40, 40, 255}, true)
	glow_material.nearest = true

	metal_material = k2.r3d_material_default()
	metal_material.tint = {1, 0.78, 0.34, 1}
	metal_material.rim_color = {}
	metal_material.metal = true
	metal_material.metallic = 1
	metal_material.roughness = 0.3

	glass_material = k2.r3d_material_default()
	glass_material.tint = {0.2, 0.5, 0.9, 0.5}
	glass_material.rim_color = {}
	glass_material.blend = true
	glass_material.double_sided = true
	premultiplied_material = glass_material
	premultiplied_material.blend_mode = .Premultiplied
	additive_material = glass_material
	additive_material.blend_mode = .Additive

	back_material = k2.r3d_material_default()
	back_material.tint = {0.9, 0.5, 0.2, 1}
	back_material.rim_color = {}
	back_material.double_sided = true
}

step :: proc() -> bool {
	if !k2.update() {
		return false
	}

	k2.clear({20, 22, 36, 255})

	camera := k2.R3d_Camera {
		position = {0, 3.2, 9},
		target = {0, 1, 0},
		fov_y_degrees = 45,
		near = 0.3,
		far = 60,
	}

	environment := k2.r3d_environment_default()
	environment.time_override = 0
	environment.sun_color = {1, 1, 1}
	environment.sun_direction = {-0.4, 0.8, 0.5}
	environment.ambient_sky = {}
	environment.ambient_ground = {}
	environment.fog_density = 0

	one: [1]k2.R3d_Instance
	k2.r3d_begin_scene(camera, environment)
	k2.r3d_draw_one(ground, ground_material, 1)
	one = {k2.r3d_instance({-2.6, 1, 0}, 1, {1, 1, 1})}
	k2.r3d_draw(sphere, glow_material, one[:])
	one = {k2.r3d_instance({0, 1, 0}, 1, {1, 1, 1})}
	k2.r3d_draw(sphere, metal_material, one[:])
	back := linalg.quaternion_angle_axis(f32(3.14159), k2.Vec3{1, 0, 0}) * linalg.quaternion_angle_axis(f32(1.2), k2.Vec3{1, 0, 0})
	one = {k2.r3d_instance({2.8, 1.4, 0}, back, {1, 1, 1})}
	k2.r3d_draw(plane, back_material, one[:])
	pane := linalg.quaternion_angle_axis(f32(1.5707), k2.Vec3{1, 0, 0})
	one = {k2.r3d_instance({0, 1, 2.2}, pane, {0.42, 1, 0.42})}
	k2.r3d_draw(plane, glass_material, one[:])
	one = {k2.r3d_instance({-2.6, 1, 2.2}, pane, {0.42, 1, 0.42})}
	k2.r3d_draw(plane, premultiplied_material, one[:])
	one = {k2.r3d_instance({2.6, 1, 2.2}, pane, {0.42, 1, 0.42})}
	k2.r3d_draw(plane, additive_material, one[:])
	k2.r3d_end_scene()

	frame += 1

	if SCREENSHOT != "" && frame == FRAMES {
		pixels, width, height, ok := k2.r3d_read_pixels({})
		ensure(ok)
		if save_screenshot(SCREENSHOT, pixels, width, height) {
			return false
		}
	}

	if SCREENSHOT == "" {
		k2.set_z(1)
		k2.draw_text(fmt.tprintf("emissive + occlusion, metal, back side, blend   %.1f ms", k2.get_frame_time() * 1000), {12, 10}, 20, k2.WHITE)
		k2.set_z(0)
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
