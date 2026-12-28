// RENDER3D: what every 3D shader of the layer shares, the built-in one (r3d_mesh_d3d11.hlsl) and the custom ones (`r3d_shader_create`): the constant buffers, the textures and samplers, the vertex input and the instance helpers. The backend compiles this file followed by the shader; a custom shader defines `vs_main` and `ps_main`.
// Resource contract: b0 Globals, b1 Material (`material_user` is `R3d_Material.user`), t0 instance data (vertex stage), t1 albedo, t2 ramp, t3 to t5 lights, t6 normal map, t7 emissive, t8 occlusion, t9 metal, t10 the sun's shadow map with the compare sampler s3 (`r3d_sun_shadow`, or a kernel of its own from `r3d_sun_shadow_cascade` and `r3d_sun_shadow_coord`; cascades lie in its quadrants). Instance texels 0-2 transform rows, 3 tint, 4 and 5 tween, 6 and 7 free for a custom shader.
cbuffer Globals : register(b0) {
	float4x4 view_proj;
	float4x4 view;
	float4 camera_position;
	float4 time;
	float4 viewport;
	float4 sun_direction;
	float4 sun_color;
	float4 ambient_sky;
	float4 ambient_ground;
	float4 fog_color;
	float4 fog_params;
	float4 wind;
	float4 wind_params;
	float4 lights;
	float4 cluster;
	float4x4 sun_shadow_matrices[4];
	float4 sun_shadow_info;
	float4 sun_shadow_params;
	float4 sun_shadow_splits;
	float4 sun_shadow_texels;
	float4 sun_shadow_biases;
	float4 sun_shadow_kernel;
	float4 user[4];
};

cbuffer Material : register(b1) {
	float4 tint;
	float4 toon;
	float4 rim_color;
	float4 rim_params;
	float4 specular;
	float4 outline_color;
	float4 outline_params;
	float4 flags;
	float4 wind_material;
	float4 normal_params;
	float4 emissive_params;
	float4 surface_params;
	float4 pipeline_params;
	float4 material_user[4];
};

Texture2D instance_data : register(t0);
Texture2D albedo_tex : register(t1);
Texture2D ramp_tex : register(t2);
Texture2D light_data : register(t3);
Texture2D cluster_grid : register(t4);
Texture2D light_indices : register(t5);
Texture2D normal_tex : register(t6);
Texture2D emissive_tex : register(t7);
Texture2D occlusion_tex : register(t8);
Texture2D metal_tex : register(t9);
Texture2D shadow_map : register(t10);
Texture2D user_tex : register(t11);
SamplerState point_smp : register(s0);
SamplerState linear_smp : register(s1);
SamplerState nearest_smp : register(s2);
SamplerComparisonState shadow_smp : register(s3);

int r3d_sun_shadow_cascade(float view_depth) {
	int last = int(sun_shadow_info.x + 0.5) - 1;
	int c = 0;
	if (c < last && view_depth > sun_shadow_splits.x) c = 1;
	if (c < last && view_depth > sun_shadow_splits.y) c = 2;
	if (c < last && view_depth > sun_shadow_splits.z) c = 3;
	return c;
}

float4 r3d_sun_shadow_coord(int c, float3 world) {
	float4 clip = mul(sun_shadow_matrices[c], float4(world, 1.0));
	float3 ndc = clip.xyz / clip.w;
	float2 uv = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
	float inside = (uv.x >= 0.0 && uv.y >= 0.0 && uv.x <= 1.0 && uv.y <= 1.0) ? 1.0 : 0.0;
	float edge = 0.5 * sun_shadow_info.y / sun_shadow_info.z;
	uv = (clamp(uv, edge, 1.0 - edge) + float2(float(uint(c) % 2u), float(uint(c) / 2u))) * sun_shadow_info.z;
	float ref = (ndc.z - sun_shadow_params.x) / (sun_shadow_params.y - sun_shadow_params.x) + sun_shadow_biases[c];
	return float4(uv, ref, inside);
}

float r3d_sun_shadow_tap(int c, float2 uv, float ref) {
	float edge = 0.5 * sun_shadow_info.y / sun_shadow_info.z;
	uv = (clamp(uv, edge, 1.0 - edge) + float2(float(uint(c) % 2u), float(uint(c) / 2u))) * sun_shadow_info.z;
	return shadow_map.SampleCmpLevelZero(shadow_smp, uv, ref);
}

float r3d_sun_shadow_kernel(int c, float2 uv, float ref, float scale) {
	int size = int(sun_shadow_info.z / sun_shadow_info.y + 0.5);
	float inv_size = 1.0 / float(size);
	float2 tuv = uv * float(size);
	float2 base = floor(tuv + 0.5);
	float s = tuv.x + 0.5 - base.x;
	float t = tuv.y + 0.5 - base.y;
	base = (base - 0.5) * inv_size;
	float step = inv_size * scale;
	float4 uw = float4(5.0 * s - 6.0, 11.0 * s - 28.0, -(11.0 * s + 17.0), -(5.0 * s + 1.0));
	float4 uo = float4((4.0 * s - 5.0) / uw.x - 3.0, (4.0 * s - 16.0) / uw.y - 1.0, -(7.0 * s + 5.0) / uw.z + 1.0, -s / uw.w + 3.0);
	float4 vw = float4(5.0 * t - 6.0, 11.0 * t - 28.0, -(11.0 * t + 17.0), -(5.0 * t + 1.0));
	float4 vo = float4((4.0 * t - 5.0) / vw.x - 3.0, (4.0 * t - 16.0) / vw.y - 1.0, -(7.0 * t + 5.0) / vw.z + 1.0, -t / vw.w + 3.0);
	float sum = 0.0;
	[unroll] for (int y = 0; y < 4; y++) {
		[unroll] for (int x = 0; x < 4; x++) {
			sum += uw[x] * vw[y] * r3d_sun_shadow_tap(c, base + float2(uo[x], vo[y]) * step, ref);
		}
	}
	return sum / 2704.0;
}

float r3d_sun_shadow_lookup(int c, float3 world, float3 n, float sin_theta) {
	if (sun_shadow_kernel.x > 0.5) {
		float scale = clamp(sun_shadow_texels.x / sun_shadow_texels[c], 0.25, 1.0);
		float4 clip = mul(sun_shadow_matrices[c], float4(world + n * ((3.0 * scale + 0.5) * 1.41421 * sin_theta * sun_shadow_texels[c]), 1.0));
		float3 ndc = clip.xyz / clip.w;
		float2 uv = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
		if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) return 1.0;
		float ref = (ndc.z - sun_shadow_params.x) / (sun_shadow_params.y - sun_shadow_params.x) + sun_shadow_biases[c];
		return r3d_sun_shadow_kernel(c, uv, ref, scale);
	}
	float4 coord = r3d_sun_shadow_coord(c, world + n * (sun_shadow_texels[c] * 2.12132 * sin_theta));
	if (coord.w < 0.5) return 1.0;
	return shadow_map.SampleCmpLevelZero(shadow_smp, coord.xy, coord.z);
}

float r3d_sun_shadow(float3 world, float3 n, float ndl, float view_depth) {
	if (sun_shadow_info.x < 0.5 || ndl <= 0.0) return 1.0;
	float sin_theta = sqrt(max(1.0 - ndl * ndl, 0.0));
	int c = r3d_sun_shadow_cascade(view_depth);
	float lit = r3d_sun_shadow_lookup(c, world, n, sin_theta);
	if (c < int(sun_shadow_info.x + 0.5) - 1) {
		float far_z = sun_shadow_splits[c];
		float near_z = c > 0 ? sun_shadow_splits[max(c - 1, 0)] : 0.0;
		float start = far_z - (far_z - near_z) * 0.1;
		if (view_depth > start) lit = lerp(lit, r3d_sun_shadow_lookup(min(c + 1, 3), world, n, sin_theta), (view_depth - start) / max(far_z - start, 0.0001));
	}
	float fade = saturate((view_depth - sun_shadow_params.z) / max(sun_shadow_params.w - sun_shadow_params.z, 0.0001));
	return lerp(1.0, lit, sun_shadow_info.w * (1.0 - fade));
}

#define SAMPLE_MATERIAL(tex, uv) (pipeline_params.z > 0.5 ? tex.Sample(nearest_smp, uv) : tex.Sample(linear_smp, uv))

// a custom shader of a smaller instance size gets INSTANCE_TEXELS defined by the backend before this file (R3d_Shader_Source.instance_texels)
#ifndef INSTANCE_TEXELS
#define INSTANCE_TEXELS 8
#endif
#define INSTANCES_PER_ROW (1024 / INSTANCE_TEXELS)

struct VS_IN {
	float3 position : POSITION;
	float3 normal : NORMAL;
	float2 uv : TEXCOORD0;
	float4 color : COLOR0;
	uint4 joints : BLENDINDICES;
	float4 weights : BLENDWEIGHT;
	float4 outline_normal : TEXCOORD1;
	uint instance : SV_InstanceID;
};

float4 fetch_instance(uint instance, uint k) {
	uint x = (instance % INSTANCES_PER_ROW) * INSTANCE_TEXELS + k;
	uint y = instance / INSTANCES_PER_ROW;
	return instance_data.Load(int3(x, y, 0));
}

float3 transform_point(float4 r0, float4 r1, float4 r2, float3 p) {
	return float3(dot(r0.xyz, p) + r0.w, dot(r1.xyz, p) + r1.w, dot(r2.xyz, p) + r2.w);
}

float3 transform_direction(float4 r0, float4 r1, float4 r2, float3 d) {
	return float3(dot(r0.xyz, d), dot(r1.xyz, d), dot(r2.xyz, d));
}

float ease(float t, int id) {
	float x = saturate(t);
	if (id == 1) return x * x;
	if (id == 2) return 1.0 - (1.0 - x) * (1.0 - x);
	if (id == 3) return x < 0.5 ? 2.0 * x * x : 1.0 - 2.0 * (1.0 - x) * (1.0 - x);
	if (id == 4) {
		float d = x - 1.0;
		return 1.0 + 2.70158 * d * d * d + 1.70158 * d * d;
	}
	return x;
}

float tween_value(float4 p0, float4 p1) {
	if (p0.w <= 0.0) return 1.0;
	float u = (time.x - p0.z) / p0.w;
	int loop_mode = int(p1.z + 0.5);
	if (loop_mode == 0) {
		u = saturate(u);
	} else if (loop_mode == 1) {
		u = frac(max(u, 0.0));
	} else {
		float m = frac(max(u, 0.0) * 0.5) * 2.0;
		u = m < 1.0 ? m : 2.0 - m;
	}
	return lerp(p0.x, p0.y, ease(u, int(p1.x + 0.5)));
}

float3 wind_offset(float3 world, float local_y, float phase) {
	float bend = wind_material.x * pow(saturate(local_y / wind_material.y), 2.0);
	if (bend <= 0.0) return float3(0.0, 0.0, 0.0);
	float t = time.x * wind.w;
	float w = sin(t + dot(world.xz, wind.xz) * 0.6 + phase) + 0.5 * wind_params.x * sin(t * 2.3 + world.x * 0.9 + phase * 1.7);
	return wind.xyz * (w * bend);
}
