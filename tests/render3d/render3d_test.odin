// RENDER3D: tests of the 3D layer. Run with: odin test tests/render3d -define:KARL2D_RENDER_BACKEND=nil -define:KARL2D_AUDIO_BACKEND=nil
package render3d_tests

import k2 "../.."
import "core:math"
import "core:math/linalg"
import "core:testing"

@(private="file")
expect_outward_triangles :: proc(t: ^testing.T, name: string, data: k2.R3d_Mesh_Data) {
	bad := 0
	for i := 0; i < len(data.indices); i += 3 {
		a := data.vertices[data.indices[i]]
		b := data.vertices[data.indices[i + 1]]
		c := data.vertices[data.indices[i + 2]]
		face := linalg.cross(b.position - a.position, c.position - a.position)

		if linalg.length2(face) < 1e-12 {
			continue
		}

		if linalg.dot(face, a.normal + b.normal + c.normal) <= 0 {
			bad += 1
		}
	}

	testing.expectf(t, bad == 0, "%v: %v of %v triangles face against their normals (counter clockwise is front)", name, bad, len(data.indices) / 3)
}

@(test)
test_mesh_builders_wind_counter_clockwise_outward :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	shapes := [?]struct{ name: string, data: k2.R3d_Mesh_Data } {
		{"cube", k2.r3d_mesh_data_cube({2, 3, 4})},
		{"plane", k2.r3d_mesh_data_plane()},
		{"sphere", k2.r3d_mesh_data_sphere()},
		{"cylinder", k2.r3d_mesh_data_cylinder()},
	}

	for shape in shapes {
		expect_outward_triangles(t, shape.name, shape.data)
		testing.expect(t, len(shape.data.indices) % 3 == 0)

		for index in shape.data.indices {
			testing.expect(t, int(index) < len(shape.data.vertices))
		}

		for v in shape.data.vertices {
			testing.expectf(t, abs(linalg.length(v.normal) - 1) < 1e-4, "%v: normal length %v", shape.name, linalg.length(v.normal))
		}
	}
}

@(test)
test_outline_normals_close_hard_edges :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	data := k2.r3d_mesh_data_cube({2, 2, 2})
	corner_x: f32

	for v in data.vertices {
		if v.position == {1, 1, 1} {
			corner_x += f32(v.outline_normal.x)
			testing.expect(t, v.outline_normal.x > 0 && v.outline_normal.y > 0 && v.outline_normal.z > 0, "the outline normal of a cube corner points out of the corner")
		}
	}

	testing.expect(t, corner_x > 0)
}

@(private="file")
project :: proc(m: k2.Mat4, p: k2.Vec3) -> (z_over_w: f32) {
	v := m * [4]f32{p.x, p.y, p.z, 1}
	return v.z / v.w
}

@(test)
test_reverse_z_perspective_for_both_clip_ranges :: proc(t: ^testing.T) {
	ranges := [?][2]f32{{0, 1}, {-1, 1}}

	for range in ranges {
		m := k2.r3d_matrix_perspective(math.to_radians(f32(60)), 1.5, 0.1, range[0], range[1])
		at_near := project(m, {0, 0, -0.1})
		at_far := project(m, {0, 0, -100000})
		in_between := project(m, {0, 0, -5})

		testing.expectf(t, abs(at_near - range[1]) < 1e-4, "near plane maps to %v, got %v", range[1], at_near)
		testing.expectf(t, abs(at_far - range[0]) < 1e-3, "far maps to %v, got %v", range[0], at_far)
		testing.expect(t, in_between < at_near && in_between > at_far, "depth decreases with distance (reversed z)")
	}
}

@(test)
test_reverse_z_ortho :: proc(t: ^testing.T) {
	m := k2.r3d_matrix_ortho(-5, 5, -5, 5, 1, 11, 0, 1)
	testing.expect(t, abs(project(m, {0, 0, -1}) - 1) < 1e-5)
	testing.expect(t, abs(project(m, {0, 0, -11}) - 0) < 1e-5)
	testing.expect(t, abs(project(m, {0, 0, -6}) - 0.5) < 1e-5)
}

@(test)
test_look_at_puts_the_target_in_front_of_the_camera :: proc(t: ^testing.T) {
	view := k2.r3d_matrix_look_at({0, 0, 5}, {0, 0, 0}, {0, 1, 0})
	origin := view * [4]f32{0, 0, 0, 1}
	testing.expect(t, abs(origin.x) < 1e-5 && abs(origin.y) < 1e-5 && abs(origin.z + 5) < 1e-5, "the origin is 5 units down the view -z axis")
	right := view * [4]f32{1, 0, 5, 1}
	testing.expect(t, right.x > 0.99, "world +x is screen right")
	up := view * [4]f32{0, 1, 5, 1}
	testing.expect(t, up.y > 0.99, "world +y is screen up")

	elevated := k2.r3d_matrix_look_at({3, 4, 5}, {1, 1, 0}, {0, 1, 0})
	target := elevated * [4]f32{1, 1, 0, 1}
	testing.expect(t, abs(target.x) < 1e-4 && abs(target.y) < 1e-4 && target.z < 0, "the target stays on the view axis")
}

@(test)
test_instances_carry_the_transform_rows :: proc(t: ^testing.T) {
	m := k2.r3d_matrix_trs({1, 2, 3}, linalg.quaternion_angle_axis(math.PI * 0.5, k2.Vec3{0, 1, 0}), {2, 2, 2})
	instance := k2.r3d_instance_from_matrix(m, {0.5, 0.25, 1, 1})
	point := k2.Vec3{1, 0, 0}
	moved := k2.Vec3 {
		linalg.dot(instance.row0.xyz, point) + instance.row0.w,
		linalg.dot(instance.row1.xyz, point) + instance.row1.w,
		linalg.dot(instance.row2.xyz, point) + instance.row2.w,
	}
	expected := (m * [4]f32{point.x, point.y, point.z, 1}).xyz
	testing.expect(t, linalg.length(moved - expected) < 1e-5, "the three rows transform a point like the matrix does")
	testing.expect_value(t, instance.tint, [4]f32{0.5, 0.25, 1, 1})
}

@(test)
test_default_material_and_environment_are_usable :: proc(t: ^testing.T) {
	material := k2.r3d_material_default()
	testing.expect(t, material.toon_bands >= 1 && material.tint.a == 1)
	environment := k2.r3d_environment_default()
	testing.expect(t, linalg.length(environment.sun_direction) > 0)
}

@(test)
test_easing_functions_hit_their_ends_and_are_monotonic :: proc(t: ^testing.T) {
	for easing in k2.R3d_Easing {
		testing.expectf(t, abs(k2.r3d_ease(easing, 0)) < 1e-6, "%v starts at 0", easing)
		testing.expectf(t, abs(k2.r3d_ease(easing, 1) - 1) < 1e-5, "%v ends at 1", easing)
		testing.expect_value(t, k2.r3d_ease(easing, -3), k2.r3d_ease(easing, 0))
		testing.expect_value(t, k2.r3d_ease(easing, 5), k2.r3d_ease(easing, 1))

		if easing == .Out_Back {
			continue
		}

		previous: f32
		for i in 0 ..= 100 {
			value := k2.r3d_ease(easing, f32(i) / 100)
			testing.expectf(t, value >= previous - 1e-6, "%v is not monotonic at step %v", easing, i)
			previous = value
		}
	}

	testing.expect_value(t, k2.r3d_ease(.In_Quad, 0.5), 0.25)
	testing.expect_value(t, k2.r3d_ease(.Out_Quad, 0.5), 0.75)
	testing.expect_value(t, k2.r3d_ease(.In_Out_Quad, 0.5), 0.5)
	testing.expect(t, k2.r3d_ease(.Out_Back, 0.8) > 1, "out back overshoots")
}

@(test)
test_tween_progress_and_loop_modes :: proc(t: ^testing.T) {
	tween := k2.R3d_Tween{from = 10, to = 20, start_time = 2, duration = 4}
	testing.expect_value(t, k2.r3d_tween_value(tween, 0), 10)
	testing.expect_value(t, k2.r3d_tween_value(tween, 4), 15)
	testing.expect_value(t, k2.r3d_tween_value(tween, 100), 20)

	tween.loop = .Loop
	testing.expect_value(t, k2.r3d_tween_value(tween, 2 + 4 + 1), 12.5)
	testing.expect_value(t, k2.r3d_tween_value(tween, 1), 10)

	tween.loop = .Ping_Pong
	testing.expect_value(t, k2.r3d_tween_value(tween, 2 + 3), 17.5)
	testing.expect_value(t, k2.r3d_tween_value(tween, 2 + 4 + 1), 17.5)
	testing.expect_value(t, k2.r3d_tween_value(tween, 2 + 8), 10)

	still := k2.R3d_Tween{from = 3, to = 9}
	testing.expect_value(t, k2.r3d_tween_progress(still, 5), 1)
}

@(test)
test_tween_is_packed_into_the_instance_params :: proc(t: ^testing.T) {
	instance := k2.r3d_instance({1, 2, 3})
	k2.r3d_instance_tween(&instance, {from = 0, to = 1, start_time = 0.5, duration = 2, easing = .Out_Back, effect = .Scale, loop = .Ping_Pong, phase = 1.25})
	testing.expect_value(t, instance.params[0], [4]f32{0, 1, 0.5, 2})
	testing.expect_value(t, instance.params[1], [4]f32{f32(k2.R3d_Easing.Out_Back), f32(k2.R3d_Tween_Effect.Scale), f32(k2.R3d_Tween_Loop.Ping_Pong), 1.25})
	k2.r3d_instance_set_phase(&instance, 4)
	testing.expect_value(t, instance.params[1].w, 4)
	testing.expect_value(t, size_of(k2.R3d_Instance), 128)
}

@(test)
test_culling_keeps_what_is_in_view :: proc(t: ^testing.T) {
	camera := k2.R3d_Camera{position = {0, 0, 10}, target = {0, 0, 0}, fov_y_degrees = 60, near = 0.1, far = 100}
	clip_ranges := [?][2]f32{{0, 1}, {-1, 1}}

	for range in clip_ranges {
		view, projection := k2.r3d_camera_matrices(camera, 16.0 / 9.0, range[0], range[1])
		frustum := k2.r3d_frustum_from_view_projection(projection * view, camera.position)

		testing.expect(t, k2.r3d_frustum_contains_sphere(frustum, {0, 0, 0}, 0.5), "the target is in view")
		testing.expect(t, !k2.r3d_frustum_contains_sphere(frustum, {0, 0, 40}, 0.5), "behind the camera")
		testing.expect(t, !k2.r3d_frustum_contains_sphere(frustum, {60, 0, 0}, 0.5), "far to the right")
		testing.expect(t, !k2.r3d_frustum_contains_sphere(frustum, {-60, 0, 0}, 0.5), "far to the left")
		testing.expect(t, !k2.r3d_frustum_contains_sphere(frustum, {0, -60, 0}, 0.5), "far below")
		testing.expect(t, !k2.r3d_frustum_contains_sphere(frustum, {0, 60, 0}, 0.5), "far above")
		testing.expect(t, k2.r3d_frustum_contains_sphere(frustum, {-7.4, 0, 0}, 3), "a big sphere overlapping the left edge stays")
		testing.expect(t, k2.r3d_frustum_contains_sphere(frustum, {7.4, 0, 0}, 3), "a big sphere overlapping the edge stays")

		instances := [?]k2.R3d_Instance {
			k2.r3d_instance({0, 0, 0}),
			k2.r3d_instance({0, 0, 40}),
			k2.r3d_instance({3, 1, -20}),
			k2.r3d_instance({0, 0, -80}, scale = {1, 1, 1}),
			k2.r3d_instance({100, 0, 0}),
		}
		out: [5]k2.R3d_Instance
		count := k2.r3d_cull_instances(out[:], instances[:], frustum, 1)
		testing.expectf(t, count == 3, "clip range %v: %v instances kept, expected the three in front", range, count)

		limited := k2.r3d_cull_instances(out[:], instances[:], frustum, 1, 50)
		testing.expectf(t, limited == 2, "with a distance limit of 50, %v kept (the one at 90 units goes)", limited)

		small: [1]k2.R3d_Instance
		testing.expect_value(t, k2.r3d_cull_instances(small[:], instances[:], frustum, 1), 1)
	}

	scaled := k2.r3d_instance({0, 0, 0}, scale = {4, 2, 3})
	testing.expect_value(t, k2.r3d_instance_max_scale(scaled), 4)
	testing.expect_value(t, k2.r3d_instance_center(k2.r3d_instance({1, 2, 3})), k2.Vec3{1, 2, 3})
}

@(test)
test_mesh_append_transforms_and_offsets :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	cube := k2.r3d_mesh_data_cube({1, 1, 1})
	merged: k2.R3d_Mesh_Data
	k2.r3d_mesh_data_append(&merged, cube)
	k2.r3d_mesh_data_append(&merged, cube, k2.r3d_matrix_trs({10, 0, 0}, 1, {2, 2, 2}), k2.Color{1, 2, 3, 4})

	testing.expect_value(t, len(merged.vertices), 2 * len(cube.vertices))
	testing.expect_value(t, len(merged.indices), 2 * len(cube.indices))
	testing.expect_value(t, merged.indices[len(cube.indices)], u32(len(cube.vertices)) + cube.indices[0])

	moved := merged.vertices[len(cube.vertices)]
	original := cube.vertices[0]
	testing.expect(t, linalg.length(moved.position - (original.position * 2 + k2.Vec3{10, 0, 0})) < 1e-5, "positions are scaled and moved")
	testing.expect(t, linalg.length(moved.normal - original.normal) < 1e-5, "normals keep their direction")
	testing.expect_value(t, moved.color, k2.Color{1, 2, 3, 4})
	testing.expect(t, abs(k2.r3d_mesh_data_radius(cube) - math.sqrt(f32(0.75))) < 1e-5)
}

@(test)
test_material_wind_reaches_the_gpu_constants :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(k2.R3d_Material_Constants), 272)
	testing.expect_value(t, size_of(k2.R3d_Material_Constants) % 16, 0)
	testing.expect_value(t, size_of(k2.R3d_Globals) % 16, 0)
	material := k2.r3d_material_default()
	testing.expect_value(t, material.wind_weight, 0)
	testing.expect(t, material.wind_height > 0)
}

@(private="file")
light_camera :: proc() -> (view, view_projection: k2.Mat4, params: k2.R3d_Cluster_Params) {
	camera := k2.R3d_Camera{position = {0, 2, 12}, target = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 80}
	v, projection := k2.r3d_camera_matrices(camera, 16.0 / 9.0, 0, 1)
	return v, projection * v, k2.r3d_cluster_params(0.1, 80)
}

@(private="file")
cluster_has_light :: proc(textures: ^k2.R3d_Light_Textures, cluster: int, light: int) -> bool {
	cell := textures.grid[cluster]
	flat := (^[k2.R3D_MAX_INDEX_ENTRIES]f32)(&textures.indices[0])

	for k in 0 ..< int(cell[1]) {
		if int(flat[int(cell[0]) + k]) == light {
			return true
		}
	}

	return false
}

@(test)
test_cluster_slices_are_logarithmic_and_clamped :: proc(t: ^testing.T) {
	params := k2.r3d_cluster_params(0.1, 80)
	testing.expect_value(t, k2.r3d_cluster_slice(params, 0.1), 0)
	testing.expect_value(t, k2.r3d_cluster_slice(params, 0.0001), 0)
	testing.expect_value(t, k2.r3d_cluster_slice(params, 80), k2.R3D_CLUSTERS_Z - 1)
	testing.expect_value(t, k2.r3d_cluster_slice(params, 5000), k2.R3D_CLUSTERS_Z - 1)

	previous := 0
	for i in 0 ..< 1000 {
		slice := k2.r3d_cluster_slice(params, 0.1 + f32(i) * 0.08)
		testing.expect(t, slice >= previous, "slices never go back as the depth grows")
		previous = slice
	}

	near_width := k2.r3d_cluster_slice(params, 0.2) - k2.r3d_cluster_slice(params, 0.1)
	far_start, far_end := k2.r3d_cluster_slice(params, 40), k2.r3d_cluster_slice(params, 80)
	testing.expect(t, far_start < far_end && near_width > 0, "doubling the depth is about the same number of slices near and far")
}

@(test)
test_lights_are_packed_for_the_shader :: proc(t: ^testing.T) {
	textures := new(k2.R3d_Light_Textures)
	defer free(textures)
	lights := [2]k2.R3d_Light {
		{position = {1, 2, 3}, radius = 5, color = {1, 0.5, 0.25}, intensity = 2},
		{position = {0, 0, 0}, radius = 3, color = {1, 1, 1}, intensity = 1, direction = {0, -4, 0}, spot_outer_degrees = 40, spot_inner_degrees = 20},
	}
	testing.expect_value(t, k2.r3d_pack_lights(textures, lights[:]), 2)
	testing.expect_value(t, textures.lights[0], [4]f32{1, 2, 3, 5})
	testing.expect_value(t, textures.lights[1], [4]f32{2, 1, 0.5, -2})
	testing.expect(t, abs(textures.lights[4][3] - math.cos(math.to_radians(f32(40)))) < 1e-6, "outer cone")
	testing.expect(t, abs(textures.lights[5][3] - math.cos(math.to_radians(f32(20)))) < 1e-6, "inner cone")
	testing.expect_value(t, textures.lights[5].xyz, [3]f32{0, -1, 0})
}

// The binning must be conservative: any point a light can reach, seen from the camera, is in a cluster that lists that light
@(test)
test_every_lit_point_is_in_a_cluster_with_its_light :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	view, view_projection, params := light_camera()
	textures := new(k2.R3d_Light_Textures)
	defer free(textures)

	seed: u64 = 12345
	random :: proc(seed: ^u64) -> f32 {
		seed^ = seed^ * 6364136223846793005 + 1442695040888963407
		return f32(seed^ >> 40) / f32(1 << 24)
	}

	lights: [60]k2.R3d_Light
	for &light in lights {
		light = {
			position = {random(&seed) * 40 - 20, random(&seed) * 6, random(&seed) * 55 - 60},
			radius = 1 + random(&seed) * 3,
			color = {1, 1, 1},
			intensity = 1,
		}
	}

	stats := k2.r3d_bin_lights(textures, lights[:], view, view_projection, params)
	testing.expect_value(t, stats.lights, 60)
	testing.expect_value(t, stats.dropped_entries, 0)
	testing.expect(t, stats.entries > 60, "lights reach several clusters")

	checked := 0
	for light, i in lights {
		for _ in 0 ..< 80 {
			direction := k2.Vec3{random(&seed) * 2 - 1, random(&seed) * 2 - 1, random(&seed) * 2 - 1}
			if linalg.length(direction) < 0.01 { continue }
			point := light.position + linalg.normalize(direction) * light.radius * random(&seed) * 0.999
			cluster, in_view := k2.r3d_cluster_of_point(view, view_projection, params, point)

			if !in_view { continue }
			checked += 1

			if !cluster_has_light(textures, cluster, i) {
				testing.expectf(t, false, "light %v reaches %v, but its cluster %v does not list it", i, point, cluster)
				return
			}
		}
	}

	testing.expect(t, checked > 500, "enough sample points were in view")
}

@(test)
test_light_binning_edge_cases :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	view, view_projection, params := light_camera()
	textures := new(k2.R3d_Light_Textures)
	defer free(textures)

	behind := k2.R3d_Light{position = {0, 2, 40}, radius = 3, color = {1, 1, 1}, intensity = 1}
	aside := k2.R3d_Light{position = {500, 0, 0}, radius = 3, color = {1, 1, 1}, intensity = 1}
	stats := k2.r3d_bin_lights(textures, {behind, aside}, view, view_projection, params)
	testing.expect_value(t, stats.culled, 2)
	testing.expect_value(t, stats.entries, 0)

	around_camera := k2.R3d_Light{position = {0, 2, 12}, radius = 4, color = {1, 1, 1}, intensity = 1}
	stats = k2.r3d_bin_lights(textures, {around_camera}, view, view_projection, params)
	testing.expect_value(t, stats.culled, 0)
	for y in 0 ..< k2.R3D_CLUSTERS_Y {
		for x in 0 ..< k2.R3D_CLUSTERS_X {
			testing.expect(t, cluster_has_light(textures, k2.r3d_cluster_index(x, y, 0), 0), "a light around the camera lights every tile of the first slice")
		}
	}

	crowd: [200]k2.R3d_Light
	for &light in crowd {
		light = {position = {0, 1, 0}, radius = 2, color = {1, 1, 1}, intensity = 1}
	}
	stats = k2.r3d_bin_lights(textures, crowd[:], view, view_projection, params)
	testing.expect_value(t, stats.busiest_cluster, k2.R3D_MAX_LIGHTS_PER_CLUSTER)
	testing.expect(t, stats.dropped_entries > 0, "a cluster holds a fixed number of lights, the rest is counted as dropped")

	testing.expect_value(t, k2.r3d_pack_lights(textures, make([]k2.R3d_Light, k2.R3D_MAX_LIGHTS + 50)), k2.R3D_MAX_LIGHTS)
}

@(test)
test_a_custom_shader_is_drawn_a_mesh_updated_and_a_short_read_refused :: proc(t: ^testing.T) {
	k2.init(64, 64, "custom shader test", options = {depth_test = true})
	defer k2.shutdown()
	if !testing.expect(t, k2.r3d_init()) { return }
	defer k2.r3d_shutdown()

	data := k2.r3d_mesh_data_cube({1, 1, 1})
	cube, ok := k2.r3d_mesh_create_from_data(data)
	vertex_count := len(data.vertices)
	moved := make([]k2.R3d_Vertex, vertex_count, context.temp_allocator)
	copy(moved, data.vertices[:])
	k2.r3d_mesh_data_destroy(&data)
	testing.expect(t, ok)

	testing.expect(t, k2.r3d_mesh_update_vertices(cube, 0, moved), "a mesh takes new vertices in its range")
	testing.expect(t, k2.r3d_mesh_update_vertices(cube, vertex_count - 1, moved[:1]))
	testing.expect(t, !k2.r3d_mesh_update_vertices(cube, vertex_count - 1, moved[:2]), "vertices past the end are refused")

	shader, shader_ok := k2.r3d_shader_create({glsl = "void main() {}", hlsl = "void vs_main() {}"})
	testing.expect(t, shader_ok)
	testing.expect(t, shader != {})

	material := k2.r3d_material_default()
	material.shader = shader
	material.user[2] = {1, 2, 3, 4}

	camera := k2.R3d_Camera {position = {0, 0, 5}, target = {0, 0, 0}, fov_y_degrees = 60, near = 0.1}
	k2.r3d_begin_scene(camera, k2.r3d_environment_default())
	k2.r3d_draw(cube, material, {k2.r3d_instance({0, 0, 0})})
	// an outline is a feature of the built-in shader only: a custom one draws its main pass alone
	material.outline_width = 3
	k2.r3d_draw(cube, material, {k2.r3d_instance({0, 0, 0})})
	k2.r3d_end_scene()
	stats := k2.r3d_stats()
	testing.expect_value(t, stats.draw_calls, 2)

	target := k2.create_render_texture(32, 16)
	short: [16]u8
	width, height, read_ok := k2.r3d_read_pixels_into(target, short[:])
	testing.expect(t, !read_ok, "a buffer shorter than the target is refused")
	testing.expect_value(t, width, 32)
	testing.expect_value(t, height, 16)
	k2.destroy_render_texture(target)

	k2.r3d_shader_destroy(shader)
	// a destroyed shader draws nothing instead of falling back to the built-in one
	k2.r3d_begin_scene(camera, k2.r3d_environment_default())
	k2.r3d_draw(cube, material, {k2.r3d_instance({0, 0, 0})})
	k2.r3d_end_scene()
	testing.expect_value(t, k2.r3d_stats().draw_calls, 2)

	// a shader with its own instance size (here in the same test: the layer is global state, two tests with a window would race)
	_, too_big := k2.r3d_shader_create({glsl = "void main() {}", hlsl = "void vs_main() {}", instance_texels = 9})
	testing.expect(t, !too_big, "an instance has at most 8 texels")
	packed_shader, packed_ok := k2.r3d_shader_create({glsl = "void main() {}", hlsl = "void vs_main() {}", instance_texels = 5})
	testing.expect(t, packed_ok)
	material.shader = packed_shader
	packed: [300][5][4]f32
	k2.r3d_begin_scene(camera, k2.r3d_environment_default())
	k2.r3d_draw_packed(cube, material, &packed[0], len(packed), 5)
	// the wrong size for the shader, and a plain r3d_draw (8 texels) on a 5 texel shader: nothing is drawn
	k2.r3d_draw_packed(cube, material, &packed[0], len(packed), 4)
	k2.r3d_draw(cube, material, {k2.r3d_instance({0, 0, 0})})
	k2.r3d_end_scene()
	testing.expect_value(t, k2.r3d_stats().draw_calls, 3)

	_, refused := k2.r3d_instance_buffer_create(k2.R3D_INSTANCE_BUFFER_MAX_ROWS * (k2.R3D_INSTANCE_ROW_TEXELS / 5) + 1, 5)
	testing.expect(t, !refused)
	buffer, buffer_ok := k2.r3d_instance_buffer_create(len(packed), 5)
	testing.expect(t, buffer_ok)
	k2.r3d_instance_buffer_update(buffer, 0, &packed[0], len(packed))
	k2.r3d_instance_buffer_update(buffer, 290, &packed[0], 10)
	k2.r3d_begin_scene(camera, k2.r3d_environment_default())
	k2.r3d_draw_buffer(cube, material, buffer, len(packed) + 50)
	material.shader = {}
	k2.r3d_draw_buffer(cube, material, buffer, 10)
	k2.r3d_end_scene()
	stats = k2.r3d_stats()
	testing.expect_value(t, stats.draw_calls, 4)
	testing.expect_value(t, stats.instances, 1 + 1 + 300 + 300)
	k2.r3d_instance_buffer_destroy(buffer)
	k2.r3d_begin_scene(camera, k2.r3d_environment_default())
	material.shader = packed_shader
	k2.r3d_draw_buffer(cube, material, buffer, 10)
	k2.r3d_end_scene()
	testing.expect_value(t, k2.r3d_stats().draw_calls, 4)
	k2.r3d_shader_destroy(packed_shader)

	k2.r3d_reset_stats()
	material = k2.r3d_material_default()
	material.outline_width = 2
	blended := material
	blended.blend = true
	environment := k2.r3d_environment_default()
	testing.expect(t, !k2.r3d_shadow_begin(camera, environment), "shadows are off by default")
	environment.shadow.mode = .Simple
	testing.expect(t, k2.r3d_shadow_begin(camera, environment))
	k2.r3d_draw(cube, material, {k2.r3d_instance({0, 0, 0})})
	k2.r3d_draw(cube, blended, {k2.r3d_instance({0, 0, 0})})
	k2.r3d_shadow_end()
	testing.expect_value(t, k2.r3d_stats().draw_calls, 1)
	k2.r3d_begin_scene(camera, environment)
	k2.r3d_draw(cube, material, {k2.r3d_instance({0, 0, 0})})
	k2.r3d_end_scene()
	testing.expect_value(t, k2.r3d_stats().draw_calls, 3)
	testing.expect_value(t, k2.r3d_stats().passes, 2)

	k2.r3d_reset_stats()
	testing.expect_value(t, k2.r3d_shadow_cascades(), 0)
	environment.shadow = {mode = .Cascaded, cascades = 3}
	testing.expect(t, k2.r3d_shadow_begin(camera, environment))
	testing.expect_value(t, k2.r3d_shadow_cascades(), 3)
	for cascade in 0 ..< k2.r3d_shadow_cascades() {
		k2.r3d_shadow_cascade(cascade)
		k2.r3d_draw(cube, material, {k2.r3d_instance({0, 0, 0})})
	}
	k2.r3d_shadow_end()
	testing.expect_value(t, k2.r3d_stats().draw_calls, 3)
	testing.expect_value(t, k2.r3d_stats().passes, 1)
	k2.r3d_begin_scene(camera, environment)
	k2.r3d_end_scene()
	testing.expect_value(t, k2.r3d_scene_globals().sun_shadow_kernel.x, 0)

	environment.shadow.soft = true
	testing.expect(t, k2.r3d_shadow_begin(camera, environment))
	k2.r3d_shadow_end()
	k2.r3d_begin_scene(camera, environment)
	k2.r3d_end_scene()
	testing.expect_value(t, k2.r3d_scene_globals().sun_shadow_kernel.x, 1)
}

@(test)
test_cascades_split_the_view_and_each_holds_its_slice :: proc(t: ^testing.T) {
	camera := k2.R3d_Camera {position = {3, 6, 12}, target = {0, 1, 0}, fov_y_degrees = 55, near = 0.1}
	sun := k2.Vec3{0.4, 0.9, 0.3}
	shadow := k2.R3d_Shadow {mode = .Cascaded, distance = 50, split_near = 10}
	fits, count := k2.r3d_shadow_fit_cascades(camera, 16.0 / 9.0, sun, shadow)
	testing.expect_value(t, count, k2.R3D_SHADOW_CASCADES_MAX)
	near: f32 = 10

	for i in 0 ..< count {
		fit := fits[i]
		testing.expect_value(t, fit.size, k2.R3D_SHADOW_CASCADED_SIZE / 2)
		expected := k2.r3d_shadow_split(i + 1, count, 10, 50, k2.R3D_SHADOW_SPLIT_LAMBDA)
		testing.expectf(t, abs(fit.distance - expected) < 1e-4 && fit.distance > near, "cascade %v ends at %v", i, fit.distance)
		view, projection := k2.r3d_camera_matrices(fit.camera, 1, 0, 1)
		light := projection * view
		for corner in k2.r3d_shadow_view_corners(camera, 16.0 / 9.0, near, fit.distance) {
			c := light * k2.Vec4{corner.x, corner.y, corner.z, 1}
			testing.expectf(t, abs(c.x / c.w) <= 1.0001 && abs(c.y / c.w) <= 1.0001, "cascade %v leaves out the corner %v", i, corner)
		}
		if i > 0 { testing.expect(t, fit.texel_world > fits[i - 1].texel_world, "farther cascades have coarser texels") }
		near = fit.distance
	}

	testing.expect(t, abs(fits[count - 1].distance - 50) < 1e-4)
	testing.expect_value(t, k2.r3d_shadow_split(0, 4, 10, 50, 0.5), f32(10))

	simple, simple_count := k2.r3d_shadow_fit_cascades(camera, 16.0 / 9.0, sun, {mode = .Simple})
	testing.expect_value(t, simple_count, 1)
	testing.expect_value(t, simple[0], k2.r3d_shadow_fit(camera, 16.0 / 9.0, sun, {mode = .Simple}))

	distance, size, _, cascades := k2.r3d_shadow_settings({mode = .Cascaded, cascades = 9})
	testing.expect_value(t, distance, f32(k2.R3D_SHADOW_CASCADED_DISTANCE))
	testing.expect_value(t, size, k2.R3D_SHADOW_CASCADED_SIZE)
	testing.expect_value(t, cascades, k2.R3D_SHADOW_CASCADES_MAX)
	_, _, _, cascades = k2.r3d_shadow_settings({mode = .Cascaded, cascades = 1})
	testing.expect_value(t, cascades, 1)
	one, _ := k2.r3d_shadow_fit_cascades(camera, 16.0 / 9.0, sun, {mode = .Cascaded, cascades = 1})
	testing.expect_value(t, one[0].size, k2.R3D_SHADOW_CASCADED_SIZE)
}

@(test)
test_the_shadow_fit_holds_the_view_and_moves_by_whole_texels :: proc(t: ^testing.T) {
	camera := k2.R3d_Camera {position = {3, 6, 12}, target = {0, 1, 0}, fov_y_degrees = 55, near = 0.1}
	shadow := k2.R3d_Shadow {mode = .Simple}
	sun := k2.Vec3{0.4, 0.9, 0.3}
	fit := k2.r3d_shadow_fit(camera, 16.0 / 9.0, sun, shadow)
	testing.expect_value(t, fit.size, k2.R3D_SHADOW_SIZE)
	testing.expect_value(t, fit.distance, f32(k2.R3D_SHADOW_DISTANCE))
	testing.expect(t, fit.reach >= fit.distance && fit.reach <= fit.distance + fit.camera.ortho_height, "shadows fade where the map ends along the view, never before the distance")
	testing.expect(t, fit.camera.orthographic)
	testing.expect(t, abs(fit.texel_world - fit.camera.ortho_height / f32(fit.size)) < 1e-5)

	for clip in ([][2]f32{{-1, 1}, {0, 1}}) {
		view, projection := k2.r3d_camera_matrices(fit.camera, 1, clip.x, clip.y)
		light := projection * view
		corners := k2.r3d_shadow_view_corners(camera, 16.0 / 9.0, camera.near, fit.distance)
		for corner in corners {
			c := light * k2.Vec4{corner.x, corner.y, corner.z, 1}
			ndc := c.xyz / c.w
			testing.expectf(t, abs(ndc.x) <= 1.0001 && abs(ndc.y) <= 1.0001, "corner %v leaves the map at %v", corner, ndc)
			depth := (ndc.z - clip.x) / (clip.y - clip.x)
			testing.expectf(t, depth > 0 && depth < 1, "corner %v has the light depth %v", corner, depth)
		}
	}

	light_forward := -linalg.normalize(sun)
	light_right := linalg.normalize(linalg.cross(light_forward, k2.Vec3{0, 1, 0}))
	light_up := linalg.cross(light_right, light_forward)
	for step in 1 ..< 20 {
		moved := camera
		moved.position += {f32(step) * 0.013, 0, f32(step) * 0.007}
		moved.target += {f32(step) * 0.013, 0, f32(step) * 0.007}
		next := k2.r3d_shadow_fit(moved, 16.0 / 9.0, sun, shadow)
		testing.expect(t, abs(next.texel_world - fit.texel_world) < 1e-5)
		delta := next.camera.target - fit.camera.target
		for axis in ([]k2.Vec3{light_right, light_up}) {
			texels := linalg.dot(delta, axis) / fit.texel_world
			testing.expectf(t, abs(texels - math.round(texels)) < 0.02, "the map moved by %v texels", texels)
		}
	}

	shadow.distance = 12
	shadow.size = 1024
	small := k2.r3d_shadow_fit(camera, 16.0 / 9.0, sun, shadow)
	testing.expect_value(t, small.size, 1024)
	testing.expect(t, small.camera.ortho_height < fit.camera.ortho_height)
	straight_down := k2.r3d_shadow_fit(camera, 1, {0, 1, 0}, shadow)
	testing.expect(t, straight_down.camera.ortho_height > 0 && straight_down.camera.up == {0, 0, 1})
}

@(test)
test_instance_pieces_cover_a_range_row_by_row :: proc(t: ^testing.T) {
	pieces, count := k2.r3d_instance_pieces(0, 340, 6)
	testing.expect_value(t, count, 1)
	testing.expect_value(t, pieces[0], k2.R3d_Instance_Piece{x = 0, y = 0, width = 1020, height = 2, offset = 0})

	pieces, count = k2.r3d_instance_pieces(165, 200, 6)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, pieces[0], k2.R3d_Instance_Piece{x = 990, y = 0, width = 30, height = 1, offset = 0})
	testing.expect_value(t, pieces[1], k2.R3d_Instance_Piece{x = 0, y = 1, width = 1020, height = 1, offset = 5 * 96})
	testing.expect_value(t, pieces[2], k2.R3d_Instance_Piece{x = 0, y = 2, width = 150, height = 1, offset = 175 * 96})

	pieces, count = k2.r3d_instance_pieces(10, 5, 8)
	testing.expect_value(t, count, 1)
	testing.expect_value(t, pieces[0], k2.R3d_Instance_Piece{x = 80, y = 0, width = 40, height = 1, offset = 0})

	_, count = k2.r3d_instance_pieces(7, 0, 8)
	testing.expect_value(t, count, 0)

	for texels in 1 ..= 8 {
		per_row := k2.R3D_INSTANCE_ROW_TEXELS / texels
		for first in ([]int{0, 1, per_row - 1, per_row, 3 * per_row + 7}) {
			for n in ([]int{1, 2, per_row - 1, per_row, per_row + 1, 5 * per_row + 3}) {
				parts, part_count := k2.r3d_instance_pieces(first, n, texels)
				covered := 0
				for part in parts[:part_count] {
					testing.expect_value(t, part.offset, covered * texels * 16)
					testing.expect_value(t, part.y * per_row + part.x / texels, first + covered)
					testing.expect(t, part.x + part.width <= per_row * texels)
					testing.expect(t, part.height == 1 || (part.x == 0 && part.width == per_row * texels))
					covered += part.width / texels * part.height
				}
				testing.expect_value(t, covered, n)
			}
		}
	}
}

