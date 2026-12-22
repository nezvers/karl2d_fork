// RENDER3D: forward toon shader of the 3D layer for GL (#version 330 core) and WebGL2 (#version 300 es). The backend prepends the version header and one of R3D_VERTEX / R3D_FRAGMENT, plus R3D_OUTLINE for the outline pass. Same resource contract and formulas as the HLSL file: block 0 globals, block 1 material, unit 0 instance data (vertex stage), unit 1 albedo, unit 2 ramp. Instance texels 0-2 transform rows, 3 tint, 4 tween (from, to, start, duration), 5 tween (easing, effect, loop, phase), 6-7 free.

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

#define INSTANCES_PER_ROW 128
#define INSTANCE_TEXELS 8

VARYING vec3 v_world_pos;
VARYING vec3 v_normal;
VARYING vec2 v_uv;
VARYING vec4 v_color;
VARYING vec4 v_instance_tint;
VARYING vec2 v_tween;
VARYING vec4 v_clip_info;
FLAT_VARYING vec4 v_card_a;
FLAT_VARYING vec4 v_card_b;
FLAT_VARYING vec4 v_card_w;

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

// Impostor cards (pipeline_params.w): the views a card reads and how visible it is, found once per instance from the viewer in the plant's frame. Instance texel 6 is
// (turn, hand over distance, dither phase, 0); normal_params is not used here, rim_params.zw is the grid of the atlas.
void card_setup(vec4 r0, vec4 r1, vec4 r2, vec4 params) {
	vec3 right = vec3(r0.x, r1.x, r2.x);
	vec3 up = vec3(r0.y, r1.y, r2.y);
	vec3 centre = vec3(r0.w, r1.w, r2.w);
	vec2 grid = rim_params.zw;
	float turn = params.x;
	float visibility = 1.0;

	if (params.y > 0.0) {
		float reach = length(vec2(length(right), length(up)));
		float mesh_start = params.y / 1.08;
		float card_start = max(0.0, (mesh_start - reach) / 1.08);
		float card_end = card_start * 1.08;
		float dist = length(camera_position.xyz - centre);
		visibility = card_end <= card_start ? (dist >= card_start ? 1.0 : 0.0) : clamp((dist - card_start) / (card_end - card_start), 0.0, 1.0);
	}

	vec3 d = normalize(camera_position.xyz - centre);
	float c = cos(turn);
	float s = sin(turn);
	vec3 local_d = vec3(c * d.x - s * d.z, d.y, s * d.x + c * d.z);
	float sum = abs(local_d.x) + max(local_d.y, 0.0) + abs(local_d.z);
	vec2 p = sum < 1e-9 ? vec2(0.0) : vec2(local_d.x, local_d.z) / sum;
	vec2 place = vec2(p.x + p.y, p.x - p.y);
	vec2 at = (place * 0.5 + 0.5) * (grid - 1.0);
	vec2 base = floor(at);
	vec2 f = at - base;
	vec2 a;
	vec2 b;
	vec2 k;
	vec3 w;

	if (f.x + f.y <= 1.0) {
		a = base; b = base + vec2(1.0, 0.0); k = base + vec2(0.0, 1.0);
		w = vec3(1.0 - f.x - f.y, f.x, f.y);
	} else {
		a = base + vec2(1.0, 0.0); b = base + vec2(0.0, 1.0); k = base + vec2(1.0, 1.0);
		w = vec3(1.0 - f.y, 1.0 - f.x, f.x + f.y - 1.0);
	}

	vec2 top = grid - 1.0;
	v_card_a = vec4(clamp(a, vec2(0.0), top), clamp(b, vec2(0.0), top));
	v_card_b = vec4(clamp(k, vec2(0.0), top), visibility, params.z);
	v_card_w = vec4(w, turn);
}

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
	v_card_a = vec4(0.0);
	v_card_b = vec4(0.0);
	v_card_w = vec4(0.0);

	if (pipeline_params.w > 0.5 && pipeline_params.w < 1.5) {
		card_setup(r0, r1, r2, fetch_instance(gl_InstanceID, 6));
	} else if (pipeline_params.w > 1.5) {
		// a mesh that a card takes over from: visibility 1 to limit / 1.08, 0 at limit
		vec4 params = fetch_instance(gl_InstanceID, 6);
		float visibility = 1.0;

		if (params.y > 0.0) {
			vec3 centre = vec3(r0.w, r1.w + params.x, r2.w);
			float dist = length(camera_position.xyz - centre);
			float mesh_start = params.y / 1.08;
			visibility = clamp((params.y - dist) / (params.y - mesh_start), 0.0, 1.0);
		}

		v_card_b = vec4(0.0, 0.0, visibility, params.z);
	}

	gl_Position = clip;
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

float fog_amount(float dist) {
	return clamp(1.0 - exp2(-fog_params.x * max(dist - fog_params.y, 0.0)), 0.0, 1.0);
}

#ifdef R3D_OUTLINE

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

vec3 card_oct_decode(vec2 e) {
	vec3 n = vec3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));

	if (n.z < 0.0) {
		n.xy = vec2((1.0 - abs(e.y)) * (e.x < 0.0 ? -1.0 : 1.0), (1.0 - abs(e.x)) * (e.y < 0.0 ? -1.0 : 1.0));
	}

	return normalize(n);
}

const int CARD_BAYER[16] = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);

// An impostor card: the three views of v_card_* blended in linear light, the coverage of one of them by interleaved gradient noise, lit by the sun and an ambient.
void card_main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy);
	int phase = int(v_card_b.w + 0.5);
	int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

	if (v_card_b.z <= (float(CARD_BAYER[index]) + 0.5) / 16.0) discard;

	vec2 grid = rim_params.zw;
	vec2 cells[3] = vec2[3](v_card_a.xy, v_card_a.zw, v_card_b.xy);
	float w[3] = float[3](v_card_w.x, v_card_w.y, v_card_w.z);
	float t = fract(52.9829189 * fract(dot(floor(gl_FragCoord.xy), vec2(0.06711056, 0.00583715))));
	int pick = t < w[0] ? 0 : (t < w[0] + w[1] ? 1 : 2);
	vec3 lin = vec3(0.0);
	vec3 n = vec3(0.0);
	float alpha = 0.0;

	for (int k = 0; k < 3; k++) {
		vec2 st = (cells[k] + v_uv) / grid;
		vec4 c = texture(albedo_tex, st);

		if (k == pick) alpha = c.a;
		if (w[k] <= 0.0) continue;

		vec4 sf = texture(normal_tex, st);
		lin += w[k] * pow(c.rgb, vec3(2.2));
		n += w[k] * card_oct_decode(sf.rg * 2.0 - 1.0);
	}

	if (alpha < 0.5) discard;

	n = normalize(n);
	float turn = v_card_w.w;
	float cs = cos(turn);
	float sn = sin(turn);
	vec3 world_n = vec3(cs * n.x + sn * n.z, n.y, -sn * n.x + cs * n.z);
	float ambient = outline_params.y;
	float shade = ambient + (1.0 - ambient) * max(dot(world_n, sun_direction.xyz), 0.0);
	frag_color = vec4(pow(lin * shade, vec3(1.0 / 2.2)), 1.0);
}

void main() {
	if (pipeline_params.w > 0.5 && pipeline_params.w < 1.5) {
		card_main();
		return;
	}

	if (pipeline_params.w > 1.5) {
		ivec2 pixel = ivec2(gl_FragCoord.xy);
		int phase = int(v_card_b.w + 0.5);
		int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

		if (v_card_b.z <= (float(CARD_BAYER[index]) + 0.5) / 16.0) discard;

		vec4 mesh_base = tint * v_instance_tint;
		if (flags.x > 0.5) mesh_base *= texture(albedo_tex, v_uv);
		if (flags.y > 0.5) mesh_base *= v_color;
		if (flags.z > 0.0 && mesh_base.a < flags.z) discard;
		vec3 mesh_n = normalize(v_normal);
		if (pipeline_params.x > 0.5 && dot(mesh_n, camera_position.xyz - v_world_pos) < 0.0) mesh_n = -mesh_n;
		float mesh_ambient = outline_params.y;
		float mesh_shade = mesh_ambient + (1.0 - mesh_ambient) * max(dot(mesh_n, sun_direction.xyz), 0.0);
		frag_color = vec4(pow(pow(mesh_base.rgb, vec3(2.2)) * mesh_shade, vec3(1.0 / 2.2)), 1.0);
		return;
	}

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

		float lit = toon_light(ndl * 0.5 + 0.5);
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
			vec3 hv = normalize(l + v);
			float shininess = 4.0 + 252.0 * (1.0 - roughness) * (1.0 - roughness);
			float highlight = ndl > 0.0 ? pow(clamp(dot(n, hv), 0.0, 1.0), shininess) : 0.0;
			color = color * (1.0 - 0.65 * metallic) + (vec3(0.04 * (1.0 - metallic)) + base.rgb * metallic) * highlight;
		}

		vec3 emit = emissive_params.rgb;

		if (emissive_params.a > 0.5) {
			emit *= texture(emissive_tex, v_uv).rgb;
		}

		color += emit;

		if (specular.a > 0.0) {
			vec3 h = normalize(l + v);
			float s = pow(clamp(dot(n, h), 0.0, 1.0), specular.a);
			color += specular.rgb * smoothstep(0.5, 0.55, s) * lit;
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

	frag_color = vec4(color, base.a);
}

#endif

#endif
