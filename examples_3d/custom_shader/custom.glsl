// RENDER3D example: a custom shader (GLSL for GL and WebGL2). The backend puts the version header, R3D_VERTEX or R3D_FRAGMENT and r3d_common.glsl in front: this file only adds its varyings and the two `main`s.
// It reads the instance's free texel 6 (x = a phase), the material's `material_user` (two colors) and the global time.

VARYING vec3 v_world_pos;
VARYING vec3 v_normal;
FLAT_VARYING float v_phase;

#ifdef R3D_VERTEX

void main() {
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec3 world = transform_point(r0, r1, r2, a_position);
	v_world_pos = world;
	v_normal = normalize(transform_direction(r0, r1, r2, a_normal));
	v_phase = fetch_instance(gl_InstanceID, 6).x;
	gl_Position = view_proj * vec4(world, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

void main() {
	float band = 0.5 + 0.5 * sin(v_world_pos.y * 6.0 + time.x * 2.0 + v_phase);
	vec3 base = mix(material_user[0].rgb, material_user[1].rgb, band);
	float lit = 0.3 + 0.7 * max(dot(normalize(v_normal), sun_direction.xyz), 0.0);
	frag_color = vec4(base * lit, 1.0);
}

#endif
