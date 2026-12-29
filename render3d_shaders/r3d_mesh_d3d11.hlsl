// RENDER3D: the built-in forward toon shader of the 3D layer (D3D11). The backend compiles r3d_common_d3d11.hlsl followed by this file. Same formulas as the GLSL file.
struct VS_OUT {
	float4 clip : SV_Position;
	float3 world_pos : TEXCOORD0;
	float3 normal : TEXCOORD1;
	float2 uv : TEXCOORD2;
	float4 color : COLOR0;
	float4 instance_tint : COLOR1;
	float2 tween : TEXCOORD3;
	float4 clip_info : TEXCOORD4;
};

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

float4 ps_main(VS_OUT i) : SV_Target {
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

		float3 surface_n = n;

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
		float shadowed = r3d_sun_shadow(i.world_pos, surface_n, dot(surface_n, l), i.clip_info.w);
		float half_lambert = ndl * 0.5 + 0.5;

		float lit = toon_light(lerp(min(half_lambert, 0.5), half_lambert, shadowed));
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
			// GGX, height correlated Smith visibility, Schlick Fresnel (the sun term of the Box3D samples) under the direct part of the
			// shade, a sun of radiance sun_color * (1 - shade floor) * pi; the pi of the distribution cancels it
			float3 highlight = float3(0.0, 0.0, 0.0);
			if (ndl > 0.0) {
				float3 hv = normalize(l + v);
				float a = max(roughness, 0.045) * max(roughness, 0.045);
				float a2 = a * a;
				float ndv = max(dot(n, v), 1e-4);
				float ndh = saturate(dot(n, hv));
				float d = ndh * ndh * (a2 - 1.0) + 1.0;
				float vis = 0.5 / (ndl * sqrt(ndv * ndv * (1.0 - a2) + a2) + ndv * sqrt(ndl * ndl * (1.0 - a2) + a2) + 1e-5);
				float3 f0 = lerp(float3(0.04, 0.04, 0.04), base.rgb, metallic);
				float t = 1.0 - saturate(dot(v, hv));
				float3 f = f0 + (1.0 - f0) * (t * t * t * t * t);
				highlight = f * (a2 / (d * d) * vis * ndl * shadowed * (1.0 - toon.w)) * sun_color.rgb;
			}
			color = color * (1.0 - 0.65 * metallic) + highlight;
		}

		float3 emit = emissive_params.rgb;

		if (emissive_params.a > 0.5) {
			emit *= SAMPLE_MATERIAL(emissive_tex, i.uv).rgb;
		}

		color += emit;

		if (specular.a > 0.0) {
			float3 h = normalize(l + v);
			float s = pow(saturate(dot(n, h)), specular.a);
			color += specular.rgb * smoothstep(0.5, 0.55, s) * lit * shadowed;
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

	return (pipeline_params.y > 1.5 && pipeline_params.y < 2.5) || pipeline_params.y > 3.5 ? float4(color * base.a, base.a) : float4(color, base.a);
}

float4 ps_shadow(VS_OUT i) : SV_Target {
	float4 base = tint * i.instance_tint;

	if (flags.z > 0.0) {
		if (flags.x > 0.5) {
			base *= SAMPLE_MATERIAL(albedo_tex, i.uv);
		}

		if (flags.y > 0.5) {
			base *= i.color;
		}

		if (int(i.tween.y + 0.5) == 2) {
			base.a *= i.tween.x;
		}

		if (base.a < flags.z) {
			discard;
		}
	}

	return float4(0.0, 0.0, 0.0, 0.0);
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
