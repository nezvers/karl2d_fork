// RENDER3D: the sun's shadow map. Simple: one orthographic map fitted to the view from the camera's near plane to `R3d_Shadow.distance`. Cascaded: up to four maps in the quadrants of one texture, each fitted to a slice of the view between PSSM splits. Every map's centre is snapped to whole texels so edges do not crawl while the camera moves.
package karl2d

import "core:math"
import "core:math/linalg"

R3D_SHADOW_BIAS_TEXELS :: 0.5
R3D_SHADOW_NORMAL_OFFSET_TEXELS :: 1.5
R3D_SHADOW_FADE :: 0.1

R3d_Shadow_Fit :: struct {
	camera: R3d_Camera,
	texel_world: f32,
	depth_range: f32,
	distance: f32,
	reach: f32,
	size: int,
}

r3d_shadow_settings :: proc(shadow: R3d_Shadow) -> (distance: f32, size: int, strength: f32, cascades: int) {
	cascaded := shadow.mode == .Cascaded
	distance = shadow.distance if shadow.distance > 0 else (R3D_SHADOW_CASCADED_DISTANCE if cascaded else R3D_SHADOW_DISTANCE)
	size = shadow.size if shadow.size > 0 else (R3D_SHADOW_CASCADED_SIZE if cascaded else R3D_SHADOW_SIZE)
	strength = clamp(shadow.strength, 0, 1) if shadow.strength > 0 else 1
	cascades = 1

	if cascaded {
		cascades = clamp(shadow.cascades, 1, R3D_SHADOW_CASCADES_MAX) if shadow.cascades > 0 else R3D_SHADOW_CASCADES_MAX
	}

	return
}

r3d_shadow_split :: proc(i, count: int, near, far, lambda: f32) -> f32 {
	f := f32(i) / f32(count)
	uniform := near + (far - near) * f
	logarithmic := near * math.pow(far / near, f)
	return lambda * logarithmic + (1 - lambda) * uniform
}

r3d_shadow_view_corners :: proc(camera: R3d_Camera, aspect, near, far: f32) -> (corners: [8]Vec3) {
	forward := linalg.normalize(camera.target - camera.position)
	up := camera.up if camera.up != {} else Vec3{0, 1, 0}
	right := linalg.normalize(linalg.cross(forward, up))
	true_up := linalg.cross(right, forward)
	fov := camera.fov_y_degrees if camera.fov_y_degrees > 0 else 60
	tan_half := math.tan(math.to_radians(fov) * 0.5)

	for d, s in ([2]f32{near, far}) {
		h := camera.ortho_height * 0.5 if camera.orthographic else d * tan_half
		w := h * aspect
		center := camera.position + forward * d

		for j in 0 ..< 4 {
			sx := w if (j & 1) != 0 else -w
			sy := h if (j & 2) != 0 else -h
			corners[s * 4 + j] = center + right * sx + true_up * sy
		}
	}

	return
}

r3d_shadow_fit_slice :: proc(camera: R3d_Camera, aspect: f32, sun_direction: Vec3, near, far: f32, size: int) -> R3d_Shadow_Fit {
	corners := r3d_shadow_view_corners(camera, aspect, near, far)
	center: Vec3

	for c in corners {
		center += c
	}

	center /= 8
	radius: f32 = 0.01

	for c in corners {
		radius = max(radius, linalg.length(c - center))
	}

	sun := linalg.normalize(sun_direction)
	up := Vec3{0, 0, 1} if abs(sun.y) > 0.999 else Vec3{0, 1, 0}
	light_forward := -sun
	light_right := linalg.normalize(linalg.cross(light_forward, up))
	light_up := linalg.cross(light_right, light_forward)
	step := 2 * radius / f32(size)
	ax := linalg.dot(light_right, center)
	ay := linalg.dot(light_up, center)
	center += light_right * (math.round(ax / step) * step - ax) + light_up * (math.round(ay / step) * step - ay)

	fit: R3d_Shadow_Fit
	fit.camera = {
		position = center + sun * (radius + R3D_SHADOW_CASTER_MARGIN),
		target = center,
		up = up,
		orthographic = true,
		ortho_height = 2 * radius,
		near = 0.01,
		far = 2 * radius + R3D_SHADOW_CASTER_MARGIN,
	}
	fit.texel_world = step
	fit.depth_range = fit.camera.far - fit.camera.near
	fit.distance = far
	fit.reach = max(linalg.dot(center - camera.position, linalg.normalize(camera.target - camera.position)) + radius, far)
	fit.size = size
	return fit
}

r3d_shadow_fit :: proc(camera: R3d_Camera, aspect: f32, sun_direction: Vec3, shadow: R3d_Shadow) -> R3d_Shadow_Fit {
	distance, size, _, _ := r3d_shadow_settings(shadow)
	near := camera.near if camera.near > 0 else 0.1
	return r3d_shadow_fit_slice(camera, aspect, sun_direction, near, max(distance, near + 0.01), size)
}

r3d_shadow_fit_cascades :: proc(camera: R3d_Camera, aspect: f32, sun_direction: Vec3, shadow: R3d_Shadow) -> (fits: [R3D_SHADOW_CASCADES_MAX]R3d_Shadow_Fit, count: int) {
	if shadow.mode != .Cascaded {
		fits[0] = r3d_shadow_fit(camera, aspect, sun_direction, shadow)
		return fits, 1
	}

	distance, size, _, cascades := r3d_shadow_settings(shadow)
	camera_near := camera.near if camera.near > 0 else 0.1
	near := shadow.split_near if shadow.split_near > 0 else camera_near
	far := max(distance, near + 0.01)
	lambda := shadow.split_lambda if shadow.split_lambda > 0 else R3D_SHADOW_SPLIT_LAMBDA
	quadrant := size / 2 if cascades > 1 else size

	for i in 0 ..< cascades {
		fits[i] = r3d_shadow_fit_slice(camera, aspect, sun_direction, r3d_shadow_split(i, cascades, near, far, lambda), r3d_shadow_split(i + 1, cascades, near, far, lambda), quadrant)
	}

	return fits, cascades
}
