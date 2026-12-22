// RENDER3D: forward toon shader of the 3D layer (D3D11). Fixed resource contract: b0 globals, b1 material, t0 instance data (vertex stage), t1 albedo, t2 ramp. Instance texels 0-2 transform rows, 3 tint, 4 tween (from, to, start, duration), 5 tween (easing, effect, loop, phase), 6-7 free.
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

#define INSTANCES_PER_ROW 128
#define INSTANCE_TEXELS 8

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

struct VS_OUT {
	float4 clip : SV_Position;
	float3 world_pos : TEXCOORD0;
	float3 normal : TEXCOORD1;
	float2 uv : TEXCOORD2;
	float4 color : COLOR0;
	float4 instance_tint : COLOR1;
	float2 tween : TEXCOORD3;
	float4 clip_info : TEXCOORD4;
	nointerpolation float4 card_a : TEXCOORD5;
	nointerpolation float4 card_b : TEXCOORD6;
	nointerpolation float4 card_w : TEXCOORD7;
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

// Impostor cards (pipeline_params.w): the views a card reads and how visible it is, found once per instance from the viewer in the plant's frame. Instance texel 6 is
// (turn, hand over distance, dither phase, 0); rim_params.zw is the grid of the atlas.
void card_setup(float4 r0, float4 r1, float4 r2, float4 params, inout VS_OUT o) {
	float3 right = float3(r0.x, r1.x, r2.x);
	float3 up = float3(r0.y, r1.y, r2.y);
	float3 centre = float3(r0.w, r1.w, r2.w);
	float2 grid = rim_params.zw;
	float turn = params.x;
	float visibility = 1.0;

	if (params.y > 0.0) {
		float reach = length(float2(length(right), length(up)));
		float mesh_start = params.y / 1.08;
		float card_start = max(0.0, (mesh_start - reach) / 1.08);
		float card_end = card_start * 1.08;
		float dist = length(camera_position.xyz - centre);
		visibility = card_end <= card_start ? (dist >= card_start ? 1.0 : 0.0) : saturate((dist - card_start) / (card_end - card_start));
	}

	float3 d = normalize(camera_position.xyz - centre);
	float c = cos(turn);
	float s = sin(turn);
	float3 local_d = float3(c * d.x - s * d.z, d.y, s * d.x + c * d.z);
	float sum = abs(local_d.x) + max(local_d.y, 0.0) + abs(local_d.z);
	float2 p = sum < 1e-9 ? float2(0.0, 0.0) : float2(local_d.x, local_d.z) / sum;
	float2 place = float2(p.x + p.y, p.x - p.y);
	float2 at = (place * 0.5 + 0.5) * (grid - 1.0);
	float2 base = floor(at);
	float2 f = at - base;
	float2 a, b, k;
	float3 w;

	if (f.x + f.y <= 1.0) {
		a = base; b = base + float2(1.0, 0.0); k = base + float2(0.0, 1.0);
		w = float3(1.0 - f.x - f.y, f.x, f.y);
	} else {
		a = base + float2(1.0, 0.0); b = base + float2(0.0, 1.0); k = base + float2(1.0, 1.0);
		w = float3(1.0 - f.y, 1.0 - f.x, f.x + f.y - 1.0);
	}

	float2 top = grid - 1.0;
	o.card_a = float4(clamp(a, 0.0, top), clamp(b, 0.0, top));
	o.card_b = float4(clamp(k, 0.0, top), visibility, params.z);
	o.card_w = float4(w, turn);
}

VS_OUT vs_common(VS_IN v, bool outline) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float4 p0 = fetch_instance(v.instance, 4);
	float4 p1 = fetch_instance(v.instance, 5);

	int effect = int(p1.y + 0.5);
	float tw = tween_value(p0, p1);

	float3 local = v.position;
	if (effect == 1) local *= tw;
	float3 world = transform_point(r0, r1, r2, local);
	if (effect == 3) world.y += tw;
	world += wind_offset(world, v.position.y, p1.w);

	float3 normal = v.normal;
	if (outline) {
		normal = v.outline_normal.xyz;
		if (dot(normal, normal) < 0.001) normal = v.normal;
	}
	float3 world_normal = normalize(transform_direction(r0, r1, r2, normal));

	float4 clip = mul(view_proj, float4(world, 1));
	if (outline) {
		float4 clip_pushed = mul(view_proj, float4(world + world_normal, 1));
		float2 direction = clip_pushed.xy / clip_pushed.w - clip.xy / clip.w;
		direction = normalize(direction + float2(1e-6, 0));
		clip.xy += direction * outline_params.x * 2.0 * viewport.zw * clip.w;
	}

	VS_OUT o;
	o.clip = clip;
	o.world_pos = world;
	o.normal = world_normal;
	o.uv = v.uv;
	o.color = v.color;
	o.instance_tint = fetch_instance(v.instance, 3);
	o.tween = float2(tw, float(effect));
	o.clip_info = float4(clip.x, clip.y, clip.w, -mul(view, float4(world, 1)).z);
	o.card_a = float4(0, 0, 0, 0);
	o.card_b = float4(0, 0, 0, 0);
	o.card_w = float4(0, 0, 0, 0);

	if (pipeline_params.w > 0.5 && pipeline_params.w < 1.5) {
		card_setup(r0, r1, r2, fetch_instance(v.instance, 6), o);
	} else if (pipeline_params.w > 1.5) {
		// a mesh that a card takes over from: visibility 1 to limit / 1.08, 0 at limit
		float4 params = fetch_instance(v.instance, 6);
		float visibility = 1.0;

		if (params.y > 0.0) {
			float3 centre = float3(r0.w, r1.w + params.x, r2.w);
			float dist = length(camera_position.xyz - centre);
			float mesh_start = params.y / 1.08;
			visibility = saturate((params.y - dist) / (params.y - mesh_start));
		}

		o.card_b = float4(0.0, 0.0, visibility, params.z);
	}

	return o;
}

VS_OUT vs_main(VS_IN v) {
	return vs_common(v, false);
}

VS_OUT vs_outline(VS_IN v) {
	return vs_common(v, true);
}

float toon_light(float t) {
	if (toon.z > 0.5) {
		return ramp_tex.Sample(linear_smp, float2(t, 0.5)).r;
	}

	float bands = max(toon.x, 1.0);
	float x = saturate(t) * bands;
	float soft = clamp(toon.y * bands, 0.001, 0.5);
	return saturate((floor(x) + smoothstep(1.0 - soft, 1.0, frac(x))) / bands);
}

int2 data_texel(int n) {
	return int2(n % 1024, n / 1024);
}

float3 cluster_lights(float3 n, float3 world, float4 clip_info) {
	int light_count = int(lights.x);
	if (light_count == 0) return float3(0.0, 0.0, 0.0);

	float2 ndc = clip_info.xy / clip_info.z;
	int cx = clamp(int((ndc.x * 0.5 + 0.5) * lights.y), 0, int(lights.y) - 1);
	int cy = clamp(int((ndc.y * 0.5 + 0.5) * lights.z), 0, int(lights.z) - 1);
	int cz = clamp(int(log(max(clip_info.w, cluster.x)) * cluster.z + cluster.w), 0, int(lights.w) - 1);
	int cluster_index = (cz * int(lights.z) + cy) * int(lights.y) + cx;

	float4 cell = cluster_grid.Load(int3(data_texel(cluster_index), 0));
	int offset = int(cell.x + 0.5);
	int count = int(cell.y + 0.5);
	float3 total = float3(0.0, 0.0, 0.0);

	[loop] for (int k = 0; k < count; k++) {
		int entry = offset + k;
		float4 index_texel = light_indices.Load(int3(data_texel(entry / 4), 0));
		int light_index = int(index_texel[entry % 4] + 0.5);

		float4 l0 = light_data.Load(int3(data_texel(light_index * 3), 0));
		float4 l1 = light_data.Load(int3(data_texel(light_index * 3 + 1), 0));
		float4 l2 = light_data.Load(int3(data_texel(light_index * 3 + 2), 0));

		float3 to_light = l0.xyz - world;
		float dist = length(to_light);
		if (dist >= l0.w) continue;

		float3 dir = to_light / max(dist, 0.0001);
		float falloff = saturate(1.0 - (dist * dist) / (l0.w * l0.w));
		falloff *= falloff;

		float cone = 1.0;
		if (l1.w > -1.5) {
			cone = smoothstep(l1.w, max(l2.w, l1.w + 0.001), dot(-dir, l2.xyz));
		}

		float lit = toon_light(saturate(dot(n, dir)) * 0.5 + 0.5);
		total += l1.xyz * (lit * falloff * cone);
	}

	return total;
}

float3 card_oct_decode(float2 e) {
	float3 n = float3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));

	if (n.z < 0.0) {
		n.xy = float2((1.0 - abs(e.y)) * (e.x < 0.0 ? -1.0 : 1.0), (1.0 - abs(e.x)) * (e.y < 0.0 ? -1.0 : 1.0));
	}

	return normalize(n);
}

// An impostor card: the three views of VS_OUT.card_* blended in linear light, the coverage of one of them by interleaved gradient noise, lit by the sun and an ambient.
float4 ps_card(VS_OUT i) : SV_Target {
	static const int bayer[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
	int2 pixel = int2(i.clip.xy);
	int phase = int(i.card_b.w + 0.5);
	int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

	if (i.card_b.z <= (float(bayer[index]) + 0.5) / 16.0) discard;

	float2 grid = rim_params.zw;
	float2 cells[3] = { i.card_a.xy, i.card_a.zw, i.card_b.xy };
	float w[3] = { i.card_w.x, i.card_w.y, i.card_w.z };
	float t = frac(52.9829189 * frac(dot(floor(i.clip.xy), float2(0.06711056, 0.00583715))));
	int pick = t < w[0] ? 0 : (t < w[0] + w[1] ? 1 : 2);
	float3 lin = float3(0.0, 0.0, 0.0);
	float3 n = float3(0.0, 0.0, 0.0);
	float alpha = 0.0;

	[unroll] for (int k = 0; k < 3; k++) {
		float2 st = (cells[k] + i.uv) / grid;
		float4 c = albedo_tex.Sample(linear_smp, st);

		if (k == pick) alpha = c.a;
		if (w[k] <= 0.0) continue;

		float4 sf = normal_tex.Sample(linear_smp, st);
		lin += w[k] * pow(c.rgb, 2.2);
		n += w[k] * card_oct_decode(sf.rg * 2.0 - 1.0);
	}

	if (alpha < 0.5) discard;

	n = normalize(n);
	float turn = i.card_w.w;
	float cs = cos(turn);
	float sn = sin(turn);
	float3 world_n = float3(cs * n.x + sn * n.z, n.y, -sn * n.x + cs * n.z);
	float ambient = outline_params.y;
	float shade = ambient + (1.0 - ambient) * max(dot(world_n, sun_direction.xyz), 0.0);
	return float4(pow(lin * shade, 1.0 / 2.2), 1.0);
}

float4 ps_main(VS_OUT i) : SV_Target {
	if (pipeline_params.w > 0.5 && pipeline_params.w < 1.5) return ps_card(i);

	if (pipeline_params.w > 1.5) {
		static const int bayer[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
		int2 pixel = int2(i.clip.xy);
		int phase = int(i.card_b.w + 0.5);
		int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

		if (i.card_b.z <= (float(bayer[index]) + 0.5) / 16.0) discard;

		float4 mesh_base = tint * i.instance_tint;
		if (flags.x > 0.5) mesh_base *= SAMPLE_MATERIAL(albedo_tex, i.uv);
		if (flags.y > 0.5) mesh_base *= i.color;
		if (flags.z > 0.0 && mesh_base.a < flags.z) discard;
		float3 mesh_n = normalize(i.normal);
		if (pipeline_params.x > 0.5 && dot(mesh_n, camera_position.xyz - i.world_pos) < 0.0) mesh_n = -mesh_n;
		float mesh_ambient = outline_params.y;
		float mesh_shade = mesh_ambient + (1.0 - mesh_ambient) * max(dot(mesh_n, sun_direction.xyz), 0.0);
		return float4(pow(pow(mesh_base.rgb, 2.2) * mesh_shade, 1.0 / 2.2), 1.0);
	}

	float4 base = tint * i.instance_tint;
	int effect = int(i.tween.y + 0.5);

	if (flags.x > 0.5) {
		base *= SAMPLE_MATERIAL(albedo_tex, i.uv);
	}

	if (flags.y > 0.5) {
		base *= i.color;
	}

	if (effect == 2) {
		base.a *= i.tween.x;
	}

	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}

	float3 color;

	if (flags.w > 0.5) {
		color = base.rgb;
	} else {
		float3 n = normalize(i.normal);

		if (pipeline_params.x > 0.5 && dot(n, camera_position.xyz - i.world_pos) < 0.0) {
			n = -n;
		}

		if (normal_params.x > 0.5) {
			float3 dp1 = ddx(i.world_pos);
			float3 dp2 = ddy(i.world_pos);
			float2 duv1 = ddx(i.uv);
			float2 duv2 = ddy(i.uv);
			float det = duv1.x * duv2.y - duv2.x * duv1.y;
			float3 tangent = (dp1 * duv2.y - dp2 * duv1.y) / (abs(det) > 1e-20 ? det : 1.0);
			float3 bitangent_ref = -(dp2 * duv1.x - dp1 * duv2.x) / (abs(det) > 1e-20 ? det : 1.0);

			if (abs(det) > 1e-20 && dot(tangent, tangent) > 1e-20) {
				float3 t = normalize(tangent - n * dot(n, tangent));
				float3 b = cross(n, t);

				if (dot(b, bitangent_ref) < 0.0) {
					b = -b;
				}

				float3 local = SAMPLE_MATERIAL(normal_tex, i.uv).rgb * 2.0 - 1.0;
				float3 bent = t * (local.x * normal_params.y) + b * (local.y * normal_params.y) + n * local.z;

				if (dot(bent, bent) > 1e-12) {
					n = normalize(bent);
				}
			}
		}

		float3 view_vec = camera_position.xyz - i.world_pos;
		float dist = length(view_vec);
		float3 v = view_vec / max(dist, 0.0001);
		float3 l = sun_direction.xyz;
		float ndl = dot(n, l);

		float lit = toon_light(ndl * 0.5 + 0.5);
		float shade = lerp(toon.w, 1.0, lit);
		float3 ambient = lerp(ambient_ground.rgb, ambient_sky.rgb, n.y * 0.5 + 0.5);
		if (surface_params.x > 0.0) {
			shade -= toon.w * surface_params.x * (1.0 - SAMPLE_MATERIAL(occlusion_tex, i.uv).r);
		}

		color = base.rgb * (ambient * (1.0 - 0.5 * lit) + sun_color.rgb * shade + cluster_lights(n, i.world_pos, i.clip_info));

		if (surface_params.y > 0.5) {
			float metallic = surface_params.z;
			float roughness = surface_params.w;

			if (surface_params.y > 1.5) {
				float3 mr = SAMPLE_MATERIAL(metal_tex, i.uv).rgb;
				roughness *= mr.g;
				metallic *= mr.b;
			}

			metallic = clamp(metallic, 0.0, 1.0);
			roughness = clamp(roughness, 0.0, 1.0);
			float3 hv = normalize(l + v);
			float shininess = 4.0 + 252.0 * (1.0 - roughness) * (1.0 - roughness);
			float highlight = ndl > 0.0 ? pow(clamp(dot(n, hv), 0.0, 1.0), shininess) : 0.0;
			color = color * (1.0 - 0.65 * metallic) + (float3(0.04 * (1.0 - metallic), 0.04 * (1.0 - metallic), 0.04 * (1.0 - metallic)) + base.rgb * metallic) * highlight;
		}

		float3 emit = emissive_params.rgb;

		if (emissive_params.a > 0.5) {
			emit *= SAMPLE_MATERIAL(emissive_tex, i.uv).rgb;
		}

		color += emit;

		if (specular.a > 0.0) {
			float3 h = normalize(l + v);
			float s = pow(saturate(dot(n, h)), specular.a);
			color += specular.rgb * smoothstep(0.5, 0.55, s) * lit;
		}

		float rim = pow(1.0 - saturate(dot(n, v)), max(rim_color.a, 0.001));
		rim = smoothstep(rim_params.x, rim_params.x + max(rim_params.y, 0.001), rim);
		color += rim_color.rgb * rim * saturate(ndl * 0.5 + 0.5);

		if (fog_params.x > 0.0) {
			float fog = 1.0 - exp2(-fog_params.x * max(dist - fog_params.y, 0.0));
			color = lerp(color, fog_color.rgb, saturate(fog));
		}
	}

	if (effect == 4) {
		color += i.tween.x;
	}

	return float4(color, base.a);
}

float4 ps_outline(VS_OUT i) : SV_Target {
	float3 color = outline_color.rgb;
	float alpha = outline_color.a;

	if (int(i.tween.y + 0.5) == 2) {
		alpha *= i.tween.x;
	}

	if (fog_params.x > 0.0) {
		float dist = length(camera_position.xyz - i.world_pos);
		float fog = 1.0 - exp2(-fog_params.x * max(dist - fog_params.y, 0.0));
		color = lerp(color, fog_color.rgb, saturate(fog));
	}

	return float4(color, alpha);
}
