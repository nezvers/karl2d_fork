// RENDER3D: what every 3D shader of the layer shares, the built-in one (r3d_mesh_d3d11.hlsl) and the custom ones (`r3d_shader_create`): the constant buffers, the textures and samplers, the vertex input and the instance helpers. The backend compiles this file followed by the shader; a custom shader defines `vs_main` and `ps_main`.
// Resource contract: b0 Globals, b1 Material (`material_user` is `R3d_Material.user`), t0 instance data (vertex stage), t1 albedo, t2 ramp, t3 to t5 lights, t6 normal map, t7 emissive, t8 occlusion, t9 metal. Instance texels 0-2 transform rows, 3 tint, 4 and 5 tween, 6 and 7 free for a custom shader.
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
SamplerState point_smp : register(s0);
SamplerState linear_smp : register(s1);
SamplerState nearest_smp : register(s2);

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
