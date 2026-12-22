// RENDER3D example: a custom shader (HLSL for D3D11). The backend compiles r3d_common_d3d11.hlsl followed by this file; it defines `vs_main` and `ps_main`.
// It reads the instance's free texel 6 (x = a phase), the material's `material_user` (two colors) and the global time.

struct V2P {
	float4 clip : SV_Position;
	float3 world : TEXCOORD0;
	float3 normal : TEXCOORD1;
	nointerpolation float phase : TEXCOORD2;
};

V2P vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float3 world = transform_point(r0, r1, r2, v.position);

	V2P o;
	o.clip = mul(view_proj, float4(world, 1));
	o.world = world;
	o.normal = normalize(transform_direction(r0, r1, r2, v.normal));
	o.phase = fetch_instance(v.instance, 6).x;
	return o;
}

float4 ps_main(V2P i) : SV_Target {
	float band = 0.5 + 0.5 * sin(i.world.y * 6.0 + time.x * 2.0 + i.phase);
	float3 base = lerp(material_user[0].rgb, material_user[1].rgb, band);
	float lit = 0.3 + 0.7 * max(dot(normalize(i.normal), sun_direction.xyz), 0.0);
	return float4(base * lit, 1.0);
}
