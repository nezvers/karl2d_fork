// RENDER3D: the built-in forward toon shader of the 3D layer for GL (#version 330 core) and WebGL2 (#version 300 es). The backend puts the version header, R3D_VERTEX or R3D_FRAGMENT (and R3D_OUTLINE for the outline pass) and r3d_common.glsl in front of this file. Same formulas as the HLSL file.

VARYING vec3 v_world_pos;
VARYING vec3 v_normal;
VARYING vec2 v_uv;
VARYING vec4 v_color;
VARYING vec4 v_instance_tint;
VARYING vec2 v_tween;
VARYING vec4 v_clip_info;

#ifdef R3D_VERTEX

void main() {
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec4 p0 = fetch_instance(gl_InstanceID, 4);
	vec4 p1 = fetch_instance(gl_InstanceID, 5);

	int effect = int(p1.y + 0.5);
	float tw = tween_value(p0, p1);

	vec3 local = a_position;
	if (effect == 1) local *= tw;
	vec3 world = transform_point(r0, r1, r2, local);
	if (effect == 3) world.y += tw;
	world += wind_offset(world, a_position.y, p1.w);

#ifdef R3D_OUTLINE
	vec3 base_normal = a_outline_normal.xyz;
	if (dot(base_normal, base_normal) < 0.001) {
		base_normal = a_normal;
	}

	vec3 world_normal = normalize(transform_direction(r0, r1, r2, base_normal));
	vec4 clip = view_proj * vec4(world, 1.0);
	vec4 clip_pushed = view_proj * vec4(world + world_normal, 1.0);
	vec2 direction = clip_pushed.xy / clip_pushed.w - clip.xy / clip.w;
	direction = normalize(direction + vec2(1e-6, 0.0));
	clip.xy += direction * outline_params.x * 2.0 * viewport.zw * clip.w;
	v_normal = world_normal;
#else
	vec4 clip = view_proj * vec4(world, 1.0);
	v_normal = normalize(transform_direction(r0, r1, r2, a_normal));
#endif

	v_world_pos = world;
	v_uv = a_uv;
	v_color = a_color;
	v_instance_tint = fetch_instance(gl_InstanceID, 3);
	v_tween = vec2(tw, float(effect));
	v_clip_info = vec4(clip.x, clip.y, clip.w, -(view * vec4(world, 1.0)).z);
	gl_Position = clip;
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

float fog_amount(float dist) {
	return clamp(1.0 - exp2(-fog_params.x * max(dist - fog_params.y, 0.0)), 0.0, 1.0);
}

#if defined(R3D_SHADOW)

void main() {
	vec4 base = tint * v_instance_tint;

	if (flags.z > 0.0) {
		if (flags.x > 0.5) {
			base *= texture(albedo_tex, v_uv);
		}

		if (flags.y > 0.5) {
			base *= v_color;
		}

		if (int(v_tween.y + 0.5) == 2) {
			base.a *= v_tween.x;
		}

		if (base.a < flags.z) {
			discard;
		}
	}

	frag_color = vec4(0.0);
}

#elif defined(R3D_OUTLINE)

void main() {
	vec3 color = outline_color.rgb;
	float alpha = outline_color.a;

	if (int(v_tween.y + 0.5) == 2) {
		alpha *= v_tween.x;
	}

	if (fog_params.x > 0.0) {
		float dist = length(camera_position.xyz - v_world_pos);
		color = mix(color, fog_color.rgb, fog_amount(dist));
	}

	frag_color = vec4(color, alpha);
}

#else

float toon_light(float t) {
	if (toon.z > 0.5) {
		return texture(ramp_tex, vec2(t, 0.5)).r;
	}

	float bands = max(toon.x, 1.0);
	float x = clamp(t, 0.0, 1.0) * bands;
	float soft = clamp(toon.y * bands, 0.001, 0.5);
	return clamp((floor(x) + smoothstep(1.0 - soft, 1.0, fract(x))) / bands, 0.0, 1.0);
}

ivec2 data_texel(int n) {
	return ivec2(n % 1024, n / 1024);
}

vec3 cluster_lights(vec3 n, vec3 world) {
	int light_count = int(lights.x);
	if (light_count == 0) return vec3(0.0);

	vec2 ndc = v_clip_info.xy / v_clip_info.z;
	int cx = clamp(int((ndc.x * 0.5 + 0.5) * lights.y), 0, int(lights.y) - 1);
	int cy = clamp(int((ndc.y * 0.5 + 0.5) * lights.z), 0, int(lights.z) - 1);
	int cz = clamp(int(log(max(v_clip_info.w, cluster.x)) * cluster.z + cluster.w), 0, int(lights.w) - 1);
	int cluster_index = (cz * int(lights.z) + cy) * int(lights.y) + cx;

	vec4 cell = texelFetch(cluster_grid, data_texel(cluster_index), 0);
	int offset = int(cell.x + 0.5);
	int count = int(cell.y + 0.5);
	vec3 total = vec3(0.0);

	for (int k = 0; k < count; k++) {
		int entry = offset + k;
		vec4 index_texel = texelFetch(light_indices, data_texel(entry / 4), 0);
		int light_index = int(index_texel[entry % 4] + 0.5);

		vec4 l0 = texelFetch(light_data, data_texel(light_index * 3), 0);
		vec4 l1 = texelFetch(light_data, data_texel(light_index * 3 + 1), 0);
		vec4 l2 = texelFetch(light_data, data_texel(light_index * 3 + 2), 0);

		vec3 to_light = l0.xyz - world;
		float dist = length(to_light);
		if (dist >= l0.w) continue;

		vec3 dir = to_light / max(dist, 0.0001);
		float falloff = clamp(1.0 - (dist * dist) / (l0.w * l0.w), 0.0, 1.0);
		falloff *= falloff;

		float cone = 1.0;
		if (l1.w > -1.5) {
			cone = smoothstep(l1.w, max(l2.w, l1.w + 0.001), dot(-dir, l2.xyz));
		}

		float lit = toon_light(clamp(dot(n, dir), 0.0, 1.0) * 0.5 + 0.5);
		total += l1.xyz * (lit * falloff * cone);
	}

	return total;
}

void main() {
	vec4 base = tint * v_instance_tint;
	int effect = int(v_tween.y + 0.5);

	if (flags.x > 0.5) {
		base *= texture(albedo_tex, v_uv);
	}

	if (flags.y > 0.5) {
		base *= v_color;
	}

	if (effect == 2) {
		base.a *= v_tween.x;
	}

	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}

	vec3 color;

	if (flags.w > 0.5) {
		color = base.rgb;
	} else {
		vec3 n = normalize(v_normal);

		if (pipeline_params.x > 0.5 && dot(n, camera_position.xyz - v_world_pos) < 0.0) {
			n = -n;
		}

		vec3 surface_n = n;

		if (normal_params.x > 0.5) {
			vec3 dp1 = dFdx(v_world_pos);
			vec3 dp2 = dFdy(v_world_pos);
			vec2 duv1 = dFdx(v_uv);
			vec2 duv2 = dFdy(v_uv);
			float det = duv1.x * duv2.y - duv2.x * duv1.y;
			vec3 tangent = (dp1 * duv2.y - dp2 * duv1.y) / (abs(det) > 1e-20 ? det : 1.0);
			vec3 bitangent_ref = -(dp2 * duv1.x - dp1 * duv2.x) / (abs(det) > 1e-20 ? det : 1.0);

			if (abs(det) > 1e-20 && dot(tangent, tangent) > 1e-20) {
				vec3 t = normalize(tangent - n * dot(n, tangent));
				vec3 b = cross(n, t);

				if (dot(b, bitangent_ref) < 0.0) {
					b = -b;
				}

				vec3 local = texture(normal_tex, v_uv).rgb * 2.0 - 1.0;
				vec3 bent = t * (local.x * normal_params.y) + b * (local.y * normal_params.y) + n * local.z;

				if (dot(bent, bent) > 1e-12) {
					n = normalize(bent);
				}
			}
		}

		vec3 view_vec = camera_position.xyz - v_world_pos;
		float dist = length(view_vec);
		vec3 v = view_vec / max(dist, 0.0001);
		vec3 l = sun_direction.xyz;
		float ndl = dot(n, l);
		float shadowed = r3d_sun_shadow(v_world_pos, surface_n, dot(surface_n, l), v_clip_info.w);
		float half_lambert = ndl * 0.5 + 0.5;

		float lit = toon_light(mix(min(half_lambert, 0.5), half_lambert, shadowed));
		float shade = mix(toon.w, 1.0, lit);
		vec3 ambient = mix(ambient_ground.rgb, ambient_sky.rgb, n.y * 0.5 + 0.5);
		if (surface_params.x > 0.0) {
			shade -= toon.w * surface_params.x * (1.0 - texture(occlusion_tex, v_uv).r);
		}

		color = base.rgb * (ambient * (1.0 - 0.5 * lit) + sun_color.rgb * shade + cluster_lights(n, v_world_pos));

		if (surface_params.y > 0.5) {
			float metallic = surface_params.z;
			float roughness = surface_params.w;

			if (surface_params.y > 1.5) {
				vec3 mr = texture(metal_tex, v_uv).rgb;
				roughness *= mr.g;
				metallic *= mr.b;
			}

			metallic = clamp(metallic, 0.0, 1.0);
			roughness = clamp(roughness, 0.0, 1.0);
			// GGX, height correlated Smith visibility, Schlick Fresnel (the sun term of the Box3D samples) under the direct part of the
			// shade, a sun of radiance sun_color * (1 - shade floor) * pi; the pi of the distribution cancels it
			vec3 highlight = vec3(0.0);
			if (ndl > 0.0) {
				vec3 hv = normalize(l + v);
				float a = max(roughness, 0.045) * max(roughness, 0.045);
				float a2 = a * a;
				float ndv = max(dot(n, v), 1e-4);
				float ndh = clamp(dot(n, hv), 0.0, 1.0);
				float d = ndh * ndh * (a2 - 1.0) + 1.0;
				float vis = 0.5 / (ndl * sqrt(ndv * ndv * (1.0 - a2) + a2) + ndv * sqrt(ndl * ndl * (1.0 - a2) + a2) + 1e-5);
				vec3 f0 = mix(vec3(0.04), base.rgb, metallic);
				float t = 1.0 - clamp(dot(v, hv), 0.0, 1.0);
				vec3 f = f0 + (vec3(1.0) - f0) * (t * t * t * t * t);
				highlight = f * (a2 / (d * d) * vis * ndl * shadowed * (1.0 - toon.w)) * sun_color.rgb;
			}
			color = color * (1.0 - 0.65 * metallic) + highlight;
		}

		vec3 emit = emissive_params.rgb;

		if (emissive_params.a > 0.5) {
			emit *= texture(emissive_tex, v_uv).rgb;
		}

		color += emit;

		if (specular.a > 0.0) {
			vec3 h = normalize(l + v);
			float s = pow(clamp(dot(n, h), 0.0, 1.0), specular.a);
			color += specular.rgb * smoothstep(0.5, 0.55, s) * lit * shadowed;
		}

		float rim = pow(1.0 - clamp(dot(n, v), 0.0, 1.0), max(rim_color.a, 0.001));
		rim = smoothstep(rim_params.x, rim_params.x + max(rim_params.y, 0.001), rim);
		color += rim_color.rgb * rim * clamp(ndl * 0.5 + 0.5, 0.0, 1.0);

		if (fog_params.x > 0.0) {
			color = mix(color, fog_color.rgb, fog_amount(dist));
		}
	}

	if (effect == 4) {
		color += v_tween.x;
	}

	frag_color = (pipeline_params.y > 1.5 && pipeline_params.y < 2.5) || pipeline_params.y > 3.5 ? vec4(color * base.a, base.a) : vec4(color, base.a);
}

#endif

#endif
