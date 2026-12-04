#[compute]
#version 450

// 8x8 tiles (64 pixels per group) so the GPU can process the image efficiently in chunks.
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;


// --------------------------------------------------
// GPU DATA
// --------------------------------------------------

struct Sphere {
    vec4 center_radius;
    vec4 material;
};

layout(set = 0, binding = 0, std430)

readonly buffer SphereBuffer {
    Sphere spheres[];
};


// Output image
layout(set = 0, binding = 1, rgba8)
uniform writeonly image2D output_image;


// Texture slots (Four image slots)
layout(set = 0, binding = 2)
uniform sampler2D texture0;

layout(set = 0, binding = 3)
uniform sampler2D texture1;

layout(set = 0, binding = 4)
uniform sampler2D texture2;

layout(set = 0, binding = 5)
uniform sampler2D texture3;


// --------------------------------------------------
// CAMERA PARAMETERS
// --------------------------------------------------


layout(push_constant, std430) uniform CameraData {

    vec4 camera_origin;
    vec4 camera_right;
    vec4 camera_up;
    vec4 camera_forward;

    // Width, height, aspect ratio, tan(FOV/2).
    vec4 image_info;

    // Number of active spheres.
    vec4 scene_info;

    // Texture rotation angle in radians.
    vec4 texture_info;

} camera;


// --------------------------------------------------
// TEXTURE LOOKUP
// --------------------------------------------------

vec3 sample_material(int material_id, vec2 uv) {

    if (material_id == 0) {
        return texture(texture0, uv).rgb;
    }

    if (material_id == 1) {
        return texture(texture1, uv).rgb;
    }

    if (material_id == 2) {
        return texture(texture2, uv).rgb;
    }

    if (material_id == 3) {
        return texture(texture3, uv).rgb;
    }
    
    // If given an unknown ID --> it returns bright magenta (1.0, 0.0, 1.0) as a debug color.
    return vec3(1.0, 0.0, 1.0);
}


// --------------------------------------------------
// RAY-SPHERE INTERSECTION
// --------------------------------------------------

float intersect_sphere(
    vec3 ray_origin,
    vec3 ray_direction,
    vec3 sphere_center,
    float sphere_radius
) {

    vec3 oc = ray_origin - sphere_center;

    float b = dot(oc, ray_direction);
    float c = dot(oc, oc) - sphere_radius * sphere_radius;

    float discriminant = b * b - c;

    if (discriminant < 0.0) {
        return -1.0;
    }

    float t = -b - sqrt(discriminant);

    if (t < 0.0) {
        t = -b + sqrt(discriminant);
    }

    if (t < 0.0) {
        return -1.0;
    }

    return t;
}


// --------------------------------------------------
// SPHERICAL TEXTURE COORDINATES
// --------------------------------------------------


vec2 sphere_uv(vec3 normal, float rotation_angle) {

    // Calculate longitude and reverse u to match the texture orientation.
    float u = 1 - (atan(normal.z, normal.x) /
              (2.0 * 3.14159265) + 0.5);

    // Calculate latitude.
    float v = acos(
        clamp(normal.y, -1.0, 1.0)
    ) / 3.14159265;

    // Rotate texture around the polar axis.
    u -= rotation_angle / (2.0 * 3.14159265);

    // Wrap texture coordinates.
    u = fract(u);

    return vec2(u, v);
}


// --------------------------------------------------
// ALL ORBITAL POSITIONS
// --------------------------------------------------

// Orbit radii. Sphere sizes still come from the CPU buffer.
const float EARTH_ORBIT_RADIUS = 5.5;
const float MOON_ORBIT_RADIUS = 1.6;
const float PI = 3.14159265;

// Tilts (Bonus 2), in degrees.
const float EARTH_AXIAL_TILT = 23.44;   // Earth's spin axis vs. ecliptic normal
const float MOON_ORBIT_TILT  = 5.14;    // Moon's orbit plane vs. ecliptic plane
const float MOON_AXIAL_TILT  = 1.54;    // Moon's spin axis vs. ecliptic normal

// The point light sits at the center of the Sun.
const vec3 LIGHT_POS = vec3(0.0);

// Fixed sphere indices (same order as sphere_data on the CPU side).
const int SUN    = 0;
const int EARTH  = 1;
const int MOON   = 2;
const int SKYBOX = 3;
const int NUM_BODIES = 4;


// --------------------------------------------------
// ROTATION HELPERS
// Positive angles are counterclockwise when viewed
// from the positive axis looking back toward the origin.
// GLSL mat3(...) takes COLUMNS, not rows.
// --------------------------------------------------

// Rotation around the +Y axis (the celestial pole / spin axis).
mat3 rotY(float a) {
    float c = cos(a);
    float s = sin(a);
    return mat3(
        vec3( c,   0.0, -s),   // column 0
        vec3(0.0,  1.0,  0.0), // column 1
        vec3( s,   0.0,  c)    // column 2
    );
}

// Rotation around the +Z axis (used to tilt axes out of the Y direction).
mat3 rotZ(float a) {
    float c = cos(a);
    float s = sin(a);
    return mat3(
        vec3( c,   s,   0.0),  // column 0
        vec3(-s,   c,   0.0),  // column 1
        vec3(0.0,  0.0, 1.0)   // column 2
    );
}


// --------------------------------------------------
// SHADOW RAYS (Bonus 1)
// --------------------------------------------------

// Returns true if something blocks the straight line from the hit
// point to the light. Only Earth and Moon can block the light:
//  - the hit body itself is skipped (its own night side is already
//    dark from N.L, and testing it would cause shadow acne),
//  - the Sun is skipped because the light is inside it,
//  - the Skybox is skipped because it surrounds everything.
bool is_in_shadow(
    vec3 hit_pos,
    vec3 normal,
    int hit_id,
    vec3 centers[NUM_BODIES],
    float radii[NUM_BODIES]
) {
    // Push the start point off the surface a little (shadow acne bias).
    vec3 origin = hit_pos + normal * 0.001;
    vec3 to_light = LIGHT_POS - origin;
    float dist_to_light = length(to_light);
    vec3 dir = to_light / dist_to_light;    // intersect_sphere() needs a unit direction

    for (int i = 0; i < NUM_BODIES; i++) {
        if (i == hit_id || i == SUN || i == SKYBOX) {
            continue;
        }

        float t_hit = intersect_sphere(origin, dir, centers[i], radii[i]);

        // Only blockers between the point and the light count.
        if (t_hit > 0.0 && t_hit < dist_to_light) {
            return true;
        }
    }
    return false;
}


// --------------------------------------------------
// PHONG SHADING (FR3)
// --------------------------------------------------

// Phong reflection with the point light at the Sun's center.
// Earth: a bit of shine (oceans). Moon: matte and rocky.
vec3 shade_phong(
    int material_id,
    vec3 albedo,
    vec3 hit_pos,
    vec3 normal,
    vec3 view_origin,
    bool shadowed
) {
    vec3 L = normalize(LIGHT_POS - hit_pos);    // toward the light
    vec3 V = normalize(view_origin - hit_pos);  // toward the camera
    vec3 R = reflect(-L, normal);               // mirror of L about N

    float ndotl = max(dot(normal, L), 0.0);

    bool is_earth = (material_id == EARTH);
    float ambient_k  = is_earth ? 0.07 : 0.06;
    float diffuse_k  = 0.95;
    float specular_k = is_earth ? 0.35 : 0.05;
    float shininess  = is_earth ? 32.0 : 8.0;

    vec3 ambient = ambient_k * albedo;

    // In shadow (or facing away from the light): ambient only.
    if (shadowed || ndotl <= 0.0) {
        return ambient;
    }

    vec3 diffuse  = diffuse_k * ndotl * albedo;
    vec3 specular = vec3(specular_k * pow(max(dot(R, V), 0.0), shininess));

    return ambient + diffuse + specular;
}

// --------------------------------------------------
// MAIN COMPUTE FUNCTION
// --------------------------------------------------

void main() {

    // Animation clock. Left/Right arrows change this value on the CPU side.
    float t = camera.texture_info.x;

    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);

    ivec2 image_size = imageSize(output_image);

    // Prevent out-of-bounds writes.
    if (pixel.x >= image_size.x ||
        pixel.y >= image_size.y) {
        return;
    }


    // --------------------------------------------------
    // GENERATE CAMERA RAY
    // --------------------------------------------------

    vec2 uv = (vec2(pixel) + vec2(0.5)) /
              vec2(image_size);

    vec2 ndc = uv * 2.0 - 1.0;

    // Flip Y axis to align the ray direction with the camera coordinates.
    ndc.y = -ndc.y;

    float aspect = camera.image_info.z;
    float tan_half_fov = camera.image_info.w;

    vec3 ray_origin = camera.camera_origin.xyz;

    vec3 ray_direction = normalize(
        camera.camera_forward.xyz
        + camera.camera_right.xyz * ndc.x * aspect * tan_half_fov
        + camera.camera_up.xyz * ndc.y * tan_half_fov
    );

    // ----- Stage 2: where each body is, and how it is turned -----

    // Every angle comes from the one clock "t."
    float theta_earth_orbit = t/12.0;       // Earth goes around the Sun in 12 Moon orbits
    float theta_earth_spin = 27.0 * t;      // Earth spins 27 times faster than the moon orbits
    float theta_moon = t + 1.2;             // Moon orbit and Moon spin use this same angle

    // Same order as sphere_data: 0 = Sun, 1 = Earth, 2 = Moon, 3 = Skybox
    vec3 centers[NUM_BODIES];
    mat3 orients[NUM_BODIES];

    // Sun: fixed at the origin, spins around Y.
    centers[SUN] = vec3(0.0);
    orients[SUN] = rotY(t);

    // Earth: circles the Sun in the X-Z plane (the ecliptic).
    // Spin happens around the local Y axis first, then that axis is
    // tilted 23.44 deg toward +X. The tilt is the same at every point
    // of the orbit, which is what gives the seasons.
    centers[EARTH] = vec3(
        EARTH_ORBIT_RADIUS * cos(theta_earth_orbit),
        0.0,
        -EARTH_ORBIT_RADIUS * sin(theta_earth_orbit)
    );
    orients[EARTH] = rotZ(-radians(EARTH_AXIAL_TILT)) * rotY(theta_earth_spin);

    // Moon: circles Earth. The flat orbit offset is tilted 5.14 deg
    // out of the ecliptic, then added to Earth's center.
    vec3 moon_offset = vec3(
        MOON_ORBIT_RADIUS * cos(theta_moon),
        0.0,
        -MOON_ORBIT_RADIUS * sin(theta_moon)
    );
    centers[MOON] = centers[EARTH] + rotZ(radians(MOON_ORBIT_TILT)) * moon_offset;

    // Tidally locked: spin angle == orbit angle. The + PI turns the middle
    // of moon.jpg (local +X) toward Earth. Its spin axis is tilted 1.54 deg
    // the other way from the orbit tilt, so it is 5.14 + 1.54 = 6.68 deg
    // from the orbit normal.
    orients[MOON] = rotZ(-radians(MOON_AXIAL_TILT)) * rotY(theta_moon + PI);

    // Skybox: fixed, not rotated.
    centers[SKYBOX] = vec3(0.0);
    orients[SKYBOX] = mat3(1.0);

    // Radii come from the CPU sphere buffer (single source of truth).
    float radii[NUM_BODIES];
    for (int i = 0; i < NUM_BODIES; i++) {
        radii[i] = spheres[i].center_radius.w;
    }


    // --------------------------------------------------
    // INTERSECT ALL SPHERES
    // --------------------------------------------------

    
    
    // start with t at infinity
    float closest_t = 3e30;

    int closest_sphere = -1;
    // centers[] only has NUM_BODIES entries, so never loop past it.
    int sphere_count = min(int(camera.scene_info.x), NUM_BODIES);

    for (int i = 0; i < sphere_count; i++) {
        vec3 center = centers[i];
        float radius = radii[i];

        float hit_t = intersect_sphere(
            ray_origin,
            ray_direction,
            center,
            radius
        );

        if (hit_t > 0.0 && hit_t < closest_t) {
            closest_t = hit_t;
            closest_sphere = i;
        }
    }
    


    // --------------------------------------------------
    // SHADE
    // --------------------------------------------------

    vec3 color;

    if (closest_sphere >= 0) {
        Sphere sphere = spheres[closest_sphere];

        vec3 hit_position = ray_origin + closest_t * ray_direction;

        // Normal in world space, measured from the body's current center.
        vec3 normal = normalize(hit_position - centers[closest_sphere]);

        // Turn the normal into the body's own frame, then look up the texture.
        // For a pure rotation, transpose() is the same as the inverse.
        vec3 local_normal = transpose(orients[closest_sphere]) * normal;
        vec2 tex_uv = sphere_uv(local_normal, 0.0);

        int material_id = int(sphere.material.x);
        vec3 albedo = sample_material(material_id, tex_uv);

        if (material_id == EARTH || material_id == MOON) {
            // Lit bodies: Phong shading from the point light in the Sun.
            // A shadow ray is only needed on the side facing the light;
            // the far side is already ambient-only.
            bool shadowed = false;
            if (dot(normal, LIGHT_POS - hit_position) > 0.0) {
                shadowed = is_in_shadow(
                    hit_position,
                    normal,
                    closest_sphere,
                    centers,
                    radii
                );
            }

            color = shade_phong(
                material_id,
                albedo,
                hit_position,
                normal,
                ray_origin,
                shadowed
            );
        }
        else {
            // Sun (it is the light) and Skybox (distant stars): unshaded.
            color = albedo;
        }
    }
    else {
        // Background gradient. Named sky_t so it doesn't hide the clock t.
        float sky_t = 0.5 * (ray_direction.y + 1.0);
        color = mix(vec3(0.05, 0.05, 0.08), vec3(0.25, 0.35, 0.5), sky_t);
    }

    // Finally store the pixel to the image (kept inside [0, 1]).
    imageStore(
        output_image,
        pixel,
        vec4(clamp(color, 0.0, 1.0), 1.0)
    );
}

