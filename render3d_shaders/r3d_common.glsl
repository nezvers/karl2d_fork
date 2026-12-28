// RENDER3D: what every 3D shader of the layer shares, the built-in one (r3d_mesh.glsl) and the custom ones (`r3d_shader_create`): the macros, the uniform blocks, the samplers, the vertex attributes and the instance helpers. The backend prepends the version header and R3D_VERTEX or R3D_FRAGMENT (R3D_OUTLINE for the outline pass of the built-in one), then this file, then the shader.
// Resource contract: block 0 Globals, block 1 Material (`material_user` is `R3d_Material.user`), unit 0 instance data (vertex stage), 1 albedo, 2 ramp, 3 to 5 lights, 6 normal map, 7 emissive, 8 occlusion, 9 metal, 10 the sun's shadow map (a depth texture with a compare sampler; `r3d_sun_shadow`, or a kernel of its own from `r3d_sun_shadow_cascade` and `r3d_sun_shadow_coord`; cascades lie in its quadrants). Instance texels 0-2 transform rows, 3 tint, 4 and 5 tween, 6 and 7 free for a custom shader.

#ifdef R3D_VERTEX
#define VARYING out
#define FLAT_VARYING flat out
#else
#define VARYING in
#define FLAT_VARYING flat in
#endif

layout(std140) uniform Globals {
	mat4 view_proj;
	mat4 view;
	vec4 camera_position;
	vec4 time;
	vec4 viewport;
	vec4 sun_direction;
	vec4 sun_color;
	vec4 ambient_sky;
	vec4 ambient_ground;
	vec4 fog_color;
	vec4 fog_params;
	vec4 wind;
	vec4 wind_params;
	vec4 lights;
	vec4 cluster;
	mat4 sun_shadow_matrices[4];
	vec4 sun_shadow_info;
	vec4 sun_shadow_params;
	vec4 sun_shadow_splits;
	vec4 sun_shadow_texels;
	vec4 sun_shadow_biases;
	vec4 sun_shadow_kernel;
	vec4 user[4];
};

layout(std140) uniform Material {
	vec4 tint;
	vec4 toon;
	vec4 rim_color;
	vec4 rim_params;
	vec4 specular;
	vec4 outline_color;
	vec4 outline_params;
	vec4 flags;
	vec4 wind_material;
	vec4 normal_params;
	vec4 emissive_params;
	vec4 surface_params;
	vec4 pipeline_params;
	vec4 material_user[4];
};

uniform sampler2D instance_data;
uniform sampler2D albedo_tex;
uniform sampler2D ramp_tex;
uniform sampler2D light_data;
uniform sampler2D cluster_grid;
uniform sampler2D light_indices;
uniform sampler2D normal_tex;
uniform sampler2D emissive_tex;
uniform sampler2D occlusion_tex;
uniform sampler2D metal_tex;
uniform sampler2D user_tex;
uniform sampler2DShadow shadow_map;

// a custom shader of a smaller instance size gets INSTANCE_TEXELS defined by the backend before this file (R3d_Shader_Source.instance_texels)
#ifndef INSTANCE_TEXELS
#define INSTANCE_TEXELS 8
#endif
#define INSTANCES_PER_ROW (1024 / INSTANCE_TEXELS)

#ifdef R3D_VERTEX

layout(location = 0) in vec3 a_position;
layout(location = 1) in vec3 a_normal;
layout(location = 2) in vec2 a_uv;
layout(location = 3) in vec4 a_color;
layout(location = 4) in uvec4 a_joints;
layout(location = 5) in vec4 a_weights;
layout(location = 6) in vec4 a_outline_normal;

vec4 fetch_instance(int instance, int k) {
	int x = (instance % INSTANCES_PER_ROW) * INSTANCE_TEXELS + k;
	int y = instance / INSTANCES_PER_ROW;
	return texelFetch(instance_data, ivec2(x, y), 0);
}

vec3 transform_point(vec4 r0, vec4 r1, vec4 r2, vec3 p) {
	return vec3(dot(r0.xyz, p) + r0.w, dot(r1.xyz, p) + r1.w, dot(r2.xyz, p) + r2.w);
}

vec3 transform_direction(vec4 r0, vec4 r1, vec4 r2, vec3 d) {
	return vec3(dot(r0.xyz, d), dot(r1.xyz, d), dot(r2.xyz, d));
}

float ease(float t, int id) {
	float x = clamp(t, 0.0, 1.0);
	if (id == 1) return x * x;
	if (id == 2) return 1.0 - (1.0 - x) * (1.0 - x);
	if (id == 3) return x < 0.5 ? 2.0 * x * x : 1.0 - 2.0 * (1.0 - x) * (1.0 - x);
	if (id == 4) {
		float d = x - 1.0;
		return 1.0 + 2.70158 * d * d * d + 1.70158 * d * d;
	}
	return x;
}

float tween_value(vec4 p0, vec4 p1) {
	if (p0.w <= 0.0) return 1.0;
	float u = (time.x - p0.z) / p0.w;
	int loop_mode = int(p1.z + 0.5);
	if (loop_mode == 0) {
		u = clamp(u, 0.0, 1.0);
	} else if (loop_mode == 1) {
		u = fract(max(u, 0.0));
	} else {
		float m = fract(max(u, 0.0) * 0.5) * 2.0;
		u = m < 1.0 ? m : 2.0 - m;
	}
	return mix(p0.x, p0.y, ease(u, int(p1.x + 0.5)));
}

vec3 wind_offset(vec3 world, float local_y, float phase) {
	float bend = wind_material.x * pow(clamp(local_y / wind_material.y, 0.0, 1.0), 2.0);
	if (bend <= 0.0) return vec3(0.0);
	float t = time.x * wind.w;
	float w = sin(t + dot(world.xz, wind.xz) * 0.6 + phase) + 0.5 * wind_params.x * sin(t * 2.3 + world.x * 0.9 + phase * 1.7);
	return wind.xyz * (w * bend);
}
#endif

#ifdef R3D_FRAGMENT
int r3d_sun_shadow_cascade(float view_depth) {
	int last = int(sun_shadow_info.x + 0.5) - 1;
	int c = 0;
	if (c < last && view_depth > sun_shadow_splits.x) c = 1;
	if (c < last && view_depth > sun_shadow_splits.y) c = 2;
	if (c < last && view_depth > sun_shadow_splits.z) c = 3;
	return c;
}

vec4 r3d_sun_shadow_coord(int c, vec3 world) {
	vec4 clip = sun_shadow_matrices[c] * vec4(world, 1.0);
	vec3 ndc = clip.xyz / clip.w;
	vec2 uv = ndc.xy * 0.5 + 0.5;
	float inside = (uv.x >= 0.0 && uv.y >= 0.0 && uv.x <= 1.0 && uv.y <= 1.0) ? 1.0 : 0.0;
	float edge = 0.5 * sun_shadow_info.y / sun_shadow_info.z;
	uv = (clamp(uv, edge, 1.0 - edge) + vec2(float(c % 2), float(c / 2))) * sun_shadow_info.z;
	float ref = (ndc.z - sun_shadow_params.x) / (sun_shadow_params.y - sun_shadow_params.x) + sun_shadow_biases[c];
	return vec4(uv, ref, inside);
}

float r3d_sun_shadow_tap(int c, vec2 uv, float ref) {
	float edge = 0.5 * sun_shadow_info.y / sun_shadow_info.z;
	uv = (clamp(uv, edge, 1.0 - edge) + vec2(float(c % 2), float(c / 2))) * sun_shadow_info.z;
	return textureLod(shadow_map, vec3(uv, ref), 0.0);
}

float r3d_sun_shadow_kernel(int c, vec2 uv, float ref, float scale) {
	int size = int(sun_shadow_info.z / sun_shadow_info.y + 0.5);
	float inv_size = 1.0 / float(size);
	vec2 tuv = uv * float(size);
	vec2 base = floor(tuv + 0.5);
	float s = tuv.x + 0.5 - base.x;
	float t = tuv.y + 0.5 - base.y;
	base = (base - 0.5) * inv_size;
	float step = inv_size * scale;
	vec4 uw = vec4(5.0 * s - 6.0, 11.0 * s - 28.0, -(11.0 * s + 17.0), -(5.0 * s + 1.0));
	vec4 uo = vec4((4.0 * s - 5.0) / uw.x - 3.0, (4.0 * s - 16.0) / uw.y - 1.0, -(7.0 * s + 5.0) / uw.z + 1.0, -s / uw.w + 3.0);
	vec4 vw = vec4(5.0 * t - 6.0, 11.0 * t - 28.0, -(11.0 * t + 17.0), -(5.0 * t + 1.0));
	vec4 vo = vec4((4.0 * t - 5.0) / vw.x - 3.0, (4.0 * t - 16.0) / vw.y - 1.0, -(7.0 * t + 5.0) / vw.z + 1.0, -t / vw.w + 3.0);
	float sum = 0.0;
	for (int y = 0; y < 4; y++) {
		for (int x = 0; x < 4; x++) {
			sum += uw[x] * vw[y] * r3d_sun_shadow_tap(c, base + vec2(uo[x], vo[y]) * step, ref);
		}
	}
	return sum / 2704.0;
}

float r3d_sun_shadow_lookup(int c, vec3 world, vec3 n, float sin_theta) {
	if (sun_shadow_kernel.x > 0.5) {
		float scale = clamp(sun_shadow_texels.x / sun_shadow_texels[c], 0.25, 1.0);
		vec4 clip = sun_shadow_matrices[c] * vec4(world + n * ((3.0 * scale + 0.5) * 1.41421 * sin_theta * sun_shadow_texels[c]), 1.0);
		vec3 ndc = clip.xyz / clip.w;
		vec2 uv = ndc.xy * 0.5 + 0.5;
		if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) return 1.0;
		float ref = (ndc.z - sun_shadow_params.x) / (sun_shadow_params.y - sun_shadow_params.x) + sun_shadow_biases[c];
		return r3d_sun_shadow_kernel(c, uv, ref, scale);
	}
	vec4 coord = r3d_sun_shadow_coord(c, world + n * (sun_shadow_texels[c] * 2.12132 * sin_theta));
	if (coord.w < 0.5) return 1.0;
	return textureLod(shadow_map, coord.xyz, 0.0);
}

float r3d_sun_shadow(vec3 world, vec3 n, float ndl, float view_depth) {
	if (sun_shadow_info.x < 0.5 || ndl <= 0.0) return 1.0;
	float sin_theta = sqrt(max(1.0 - ndl * ndl, 0.0));
	int c = r3d_sun_shadow_cascade(view_depth);
	float lit = r3d_sun_shadow_lookup(c, world, n, sin_theta);
	if (c < int(sun_shadow_info.x + 0.5) - 1) {
		float far_z = sun_shadow_splits[c];
		float near_z = c > 0 ? sun_shadow_splits[max(c - 1, 0)] : 0.0;
		float start = far_z - (far_z - near_z) * 0.1;
		if (view_depth > start) lit = mix(lit, r3d_sun_shadow_lookup(min(c + 1, 3), world, n, sin_theta), (view_depth - start) / max(far_z - start, 0.0001));
	}
	float fade = clamp((view_depth - sun_shadow_params.z) / max(sun_shadow_params.w - sun_shadow_params.z, 0.0001), 0.0, 1.0);
	return mix(1.0, lit, sun_shadow_info.w * (1.0 - fade));
}
#endif
