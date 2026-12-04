# CPSC 453 — Homework 4: Virtual Orrery & Realtime Raytracing
## Complete Implementation Plan (Base Assignment + Bonus 1 & Bonus 2)

---

## 1. Assignment Overview & Grading Breakdown

| Component | Points | Target Files |
|---|---:|---|
| **FR1**: 4 Spheres & Texture Mapping (Sun, Earth, Moon, Skybox) | 5 | `scenes/main.tscn`, `scripts/ray_tracer.gd`, `shaders/raytrace.glsl` |
| **FR2**: Heliocentric Transformations, Lock-Step Periods & Keyboard Controls | 5 | `shaders/raytrace.glsl`, `scripts/ray_tracer.gd` |
| **FR3**: Point Light at Sun Center & Phong Shading | 5 | `shaders/raytrace.glsl` |
| **Bonus 1**: Shadow Rays (Solar & Lunar Eclipses) | +2 | `shaders/raytrace.glsl` |
| **Bonus 2**: Earth & Lunar Axial/Orbital Tilts | +4 | `shaders/raytrace.glsl` |
| **TA Demo** (Tutorial walkthrough in MS 239) | 10 | Live run + code explanation |
| **Declaration & Reflection File** | 2 | `DECLARARION AND REFLECTION.txt` |
| **Total** | **27 (+6 bonus)** | |

---

## 2. Project Architecture & Conventions

### Files in the Cleaned Workspace
- `project.godot` — Godot 4 project settings and `rotate_left` (Left Arrow) / `rotate_right` (Right Arrow) input bindings
- `scenes/main.tscn` — Main scene (`CameraRig/Camera3D`, `RayTracer`, `CanvasLayer/TextureRect`)
- `scripts/camera_rig.gd` — Arcball orbit (LMB), pan (RMB/MMB), zoom (mouse wheel)
- `scripts/ray_tracer.gd` — Sets up `RenderingDevice`, buffers, 4 texture slots, push constants, and compute dispatch
- `shaders/raytrace.glsl` — GLSL `#version 450` compute shader where all raytracing, animation, shading, shadows, and tilts live
- `textures/` — `sun.jpg`, `earth.jpg`, `moon.jpg`, `background.jpg`
- `DECLARARION AND REFLECTION.txt` — Required submission document
- `.gitignore` — keeps the `.godot/` import cache out of version control

### Interface Contract (Do Not Break)
Keep the existing GPU resource bindings and push-constant layout in `scripts/ray_tracer.gd` and `shaders/raytrace.glsl` unchanged:
- `binding = 0`: `SphereBuffer` (`std430` storage buffer of `Sphere { vec4 center_radius; vec4 material; }`)
- `binding = 1`: `output_image` (`rgba8` `writeonly image2D`, `1024×1024`, `8×8` workgroups)
- `bindings = 2..5`: `texture0..texture3` (`sampler2D`)
- `push_constant`: `camera_origin`, `camera_right`, `camera_up`, `camera_forward`, `image_info`, `scene_info`, `texture_info` (`texture_info.x = rotation_radians`)

### Coordinate System & Math Conventions
- **Right-Handed, Y-Up** (matches `Camera3D`, `camera_rig.gd` `Vector3.UP`, and `sphere_uv()`):
  - **Ecliptic Plane**: the `X–Z` plane (`y = 0`)
  - **Ecliptic North**: `+Y`
  - **Prograde (Counterclockwise) Orbit & Spin** (viewed from above `+Y`): right-handed positive rotation around `+Y` (`+X → -Z → -X → +Z`), which moves surface features West-to-East on `earth.jpg` and matches the starter `sphere_uv()` longitude formula `u = 1.0 - (atan(n.z, n.x) / (2π) + 0.5)`.
- **GLSL Column-Major Rotation Matrices**:
  ```glsl
  mat3 rotY(float a) {
      float c = cos(a), s = sin(a);
      return mat3(
          vec3( c,  0.0, -s), // column 0
          vec3(0.0, 1.0, 0.0), // column 1
          vec3( s,  0.0,  c)  // column 2
      );
  }

  mat3 rotZ(float a) {
      float c = cos(a), s = sin(a);
      return mat3(
          vec3( c,   s, 0.0), // column 0
          vec3(-s,   c, 0.0), // column 1
          vec3(0.0, 0.0, 1.0) // column 2
      );
  }
  ```
- **Local-Space UV Mapping**:
  - Give each body a `3×3` world-orientation matrix `R_body` (mapping local → world).
  - At a hit point with world normal `N_world = normalize(hit_pos - center)`, transform to local space using `N_local = transpose(R_body) * N_world`, then compute `uv = sphere_uv(N_local, 0.0)`.
  - This automatically handles axial spin, tidal locking, and arbitrarily tilted axes with zero polar pinching or seam distortion.

---

## 3. Scene Parameters (Tuned for Visibility & Eclipses)

| Body | ID (`material`) | Texture Slot | Sphere Radius | Orbit Radius | Period Ratio (vs. Moon = `1.0`) | Angular Rate (`rad` per unit `t`) |
|---|---:|---|---:|---:|---|---|
| **Sun** | `0` | `sun.jpg` | `1.50` | `0.00` (origin) | 27 days (`1×`) | `1.0 * t` |
| **Earth** | `1` | `earth.jpg` | `0.65` | `5.50` (around Sun) | Orbit: about `12×` the Moon (`12 × 27 = 324` days, the assignment's "about 12 times", not exactly 365)<br>Spin: 1 day (`1/27×`) | Orbit: `t / 12.0`<br>Spin: `27.0 * t` *(lower the `27` if the continents blur; keep it much faster than the Moon)* |
| **Moon** | `2` | `moon.jpg` | `0.22` | `1.60` (around Earth) | Orbit: 27 days (`1×`)<br>Spin: 27 days (`1×`, tidally locked) | Orbit: `theta_moon = t + 1.2`<br>Spin: `rotY(theta_moon + PI)` so the middle of `moon.jpg` faces Earth |
| **Skybox** | `3` | `background.jpg` | `80.0` | `0.00` (origin) | Static | `0.0` |

> **Why these numbers work well:**
> - **Framing**: With `camera_rig.gd` starting at `distance = 13.0` (`fov = 60°`), the full Earth–Moon orbit (`±7.1`) fits inside the viewport on launch.
> - **Skybox safety**: Skybox radius `80.0` is strictly larger than `max_distance = 30.0` plus generous panning, so the camera never exits the skybox.
> - **Initial lunar phase (`1.2` rad)**: Puts the Moon off the Sun–Earth line, so it is not sitting in Earth's shadow at `t = 0`. From the default camera it starts behind Earth and comes into view as you hold Right Arrow. The `1.2` is a constant added to `t`; it is not the starting value of `t`. `t` starts at `0.0` in `scripts/ray_tracer.gd` (`rotation_radians`).
> - **Eclipses under Bonus 2 tilt**: Max lunar vertical offset is `1.60 * sin(5.14°) ≈ 0.143`, which is well inside Earth's radius (`0.65`) and projected umbra radius at lunar distance (`0.65 * 7.1 / 5.5 ≈ 0.84`), ensuring both solar and lunar eclipses are clearly visible—especially near the nodal crossings (`cos(θ_moon) = 0`).

---

## 4. Stage-by-Stage Implementation Plan

### Stage 0: Scene & Texture Slot Wiring — done
**Files**: `scenes/main.tscn`, `scripts/ray_tracer.gd`, `scripts/camera_rig.gd`

1. In `scenes/main.tscn`, assign the 4 textures as `ext_resource` entries into `RayTracer.texture_slots` in exact index order:
   - `0`: `res://textures/sun.jpg`
   - `1`: `res://textures/earth.jpg`
   - `2`: `res://textures/moon.jpg`
   - `3`: `res://textures/background.jpg`
2. In `scripts/ray_tracer.gd`:
   - Populate `sphere_data` with 4 entries (`material` `0`, `1`, `2`, `3`) using the radii from Section 3 so `camera.scene_info.x == 4.0` and radii/IDs come from one place.
   - Tune `rotation_speed` (e.g., `0.8` rad/s) so holding Left/Right Arrow yields smooth, controllable motion.
3. In `scripts/camera_rig.gd`:
   - Set default `distance := 13.0` (keep `min_distance := 2.0`, `max_distance := 30.0`) so the whole system is framed immediately when the app starts.

**Stage 0 Verification**: Open project in Godot 4; confirm zero console/import errors and all 4 textures bind without falling back to white.

---

### Stage 1: Functional Requirement 1 — Four Textured Spheres (5 pts) — done
**Files**: `scripts/ray_tracer.gd` (radii, material IDs, starting centers), `shaders/raytrace.glsl` (starter loop)

No extra shader placement code was added for this stage. The starter already loops over every sphere in the buffer, intersects it, and samples its texture.

1. `sphere_data` holds Sun, Earth, Moon, and Skybox with radii `1.5`, `0.65`, `0.22`, `80.0` and material IDs `0..3`. The buffer centers are the pose at `t = 0`. Stage 2 replaces those centers every frame.
2. `intersect_sphere()` already handles a ray that starts inside the skybox: it tries `t = -b - sqrt(d)` and falls back to `t = -b + sqrt(d)` when that is negative. `ray_direction` stays normalized.
3. Each hit uses `sphere_uv()` and `sample_material()`. Stage 2 passes the normal in the body's own frame and a rotation angle of `0.0`, so the texture is not spun a second time.
4. The starter's directional light stays on until Stage 3. Sun and skybox are not unshaded yet.

**Stage 1 Verification**: Sun, Earth, and the starry skybox show their textures. The Moon starts behind Earth and appears once time moves. Orbit, pan, and zoom show no missing textures or skybox clipping. In the embedded game view, click `Input` on the game-window toolbar or the clicks and keys go to the editor instead of the game.

---

### Stage 2: Functional Requirement 2 — Lock-Step Transformations & Controls (5 pts) — done
**Files**: `shaders/raytrace.glsl`, `scripts/ray_tracer.gd`

1. `rotY(float a)` and `rotZ(float a)` are in `shaders/raytrace.glsl`. `mat3(...)` is filled by columns.
2. `float t = camera.texture_info.x;` at the top of `main()`. It starts at `0.0`.
3. Each frame, before the intersection loop, fill `centers[4]` and `orients[4]`. Radii still come from `spheres[i].center_radius.w`. The loop variable for the hit distance is `hit_t`, so it does not hide the clock `t`.
   - **Sun (`0`)**:
     - `centers[0] = vec3(0.0);`
     - `orients[0] = rotY(t);` (same period as the Moon)
   - **Earth (`1`)**:
     - `float theta_earth_orbit = t / 12.0;` (about 12 Moon orbits; `12 × 27 = 324` days)
     - `float theta_earth_spin = 27.0 * t;` (one Earth day per Moon orbit)
     - `centers[1] = vec3(EARTH_ORBIT_RADIUS * cos(theta_earth_orbit), 0.0, -EARTH_ORBIT_RADIUS * sin(theta_earth_orbit));`
     - `orients[1] = rotY(theta_earth_spin);` *(Stage 5 multiplies a `rotZ(-23.44°)` on the left)*
   - **Moon (`2`)**:
     - `float theta_moon = t + 1.2;`
     - `vec3 moon_offset = vec3(MOON_ORBIT_RADIUS * cos(theta_moon), 0.0, -MOON_ORBIT_RADIUS * sin(theta_moon));`
     - `centers[2] = centers[1] + moon_offset;` *(addition, not a component multiply; Stage 5 tilts `moon_offset` with `rotZ(+5.14°)`) *
     - `orients[2] = rotY(theta_moon + PI);` *(Stage 5 multiplies `rotZ(-1.54°)` on the left and keeps the `+ PI`)*
   - **Skybox (`3`)**:
     - `centers[3] = vec3(0.0);`
     - `orients[3] = mat3(1.0);`
4. The world normal is measured from the moving center. The texture lookup uses the body's own frame, with no extra spin:
   ```glsl
   vec3 normal = normalize(hit_position - centers[closest_sphere]);
   vec3 local_normal = transpose(orients[closest_sphere]) * normal;
   vec2 tex_uv = sphere_uv(local_normal, 0.0);
   ```
   Passing `t` into `sphere_uv` as well would spin every texture a second time.
5. **Moon facing.** `rotY(theta_moon)` alone points the Moon's local `+X` axis (the middle of `moon.jpg`) away from Earth, so the texture seam faces Earth. Adding `PI` turns that face around: local `+X` points from the Moon toward Earth at every point on the orbit, and the spin rate is unchanged, so the lock stays.
6. Verify keyboard controls:
   - **Right Arrow** (`rotate_right`): increases `rotation_radians` → forward in time (CCW orbits & spins).
   - **Left Arrow** (`rotate_left`): decreases `rotation_radians` → exact reverse in time.

**Stage 2 Verification**:
- Earth completes 1 orbit around the Sun for every ~12 orbits of the Moon around Earth.
- Earth spins rapidly compared to the Sun and Moon.
- Sun and Moon rotate at the same angular rate.
- The **exact same face of the Moon** remains pointed toward Earth throughout a full lunar orbit.

---

### Stage 3: Functional Requirement 3 — Point Light & Phong Shading (5 pts) — done
**File**: `shaders/raytrace.glsl`

1. Place a point light at the center of the Sun: `const vec3 LIGHT_POS = vec3(0.0);`. Named indices `SUN = 0`, `EARTH = 1`, `MOON = 2`, `SKYBOX = 3` and `NUM_BODIES = 4` sit next to it, so the shader never uses bare `0..3`.
2. Apply material-appropriate shading at the closest hit:
   - **Sun (`SUN`)** & **Skybox (`SKYBOX`)**: unshaded (`color = albedo`).
   - **Earth (`EARTH`)** & **Moon (`MOON`)**: Phong lighting model, in its own helper `shade_phong()`:
     ```glsl
     vec3 shade_phong(int material_id, vec3 albedo, vec3 hit_pos,
                      vec3 normal, vec3 view_origin, bool shadowed) {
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
     ```
     The early `return ambient` covers both the night side and the Stage 4 shadow, so there is one place where diffuse and specular get switched off.
3. Clamp final color to `[0.0, 1.0]` before `imageStore()`: `vec4(clamp(color, 0.0, 1.0), 1.0)`.

**Stage 3 Verification**:
- Sun and stars render at full texture brightness with no dark side.
- Earth and Moon show crisp day/night terminators always facing the Sun as they orbit.
- Earth shows a clean specular highlight (noticeable on oceans/lit hemisphere) while the Moon looks matte and rocky.

---

### Stage 4: Bonus 1 — Shadow Rays (2 pts) — done
**File**: `shaders/raytrace.glsl`

1. Implement a shadow-occlusion function tested from Earth and Moon hit points toward `LIGHT_POS` (the light position is the shader constant, so it is not a parameter):
   ```glsl
   bool is_in_shadow(
       vec3 hit_pos,
       vec3 normal,
       int hit_id,
       vec3 centers[NUM_BODIES],
       float radii[NUM_BODIES]
   ) {
       vec3 origin = hit_pos + normal * 0.001; // bias to prevent shadow acne
       vec3 to_light = LIGHT_POS - origin;
       float dist_to_light = length(to_light);
       vec3 dir = to_light / dist_to_light;    // normalized for intersect_sphere()

       for (int i = 0; i < NUM_BODIES; i++) {
           // Skip self, the Sun (light source itself), and the Skybox
           if (i == hit_id || i == SUN || i == SKYBOX) {
               continue;
           }
           float t_hit = intersect_sphere(origin, dir, centers[i], radii[i]);
           if (t_hit > 0.0 && t_hit < dist_to_light) {
               return true;
           }
       }
       return false;
   }
   ```
2. `radii[NUM_BODIES]` is filled once in `main()` from `spheres[i].center_radius.w`, so the CPU buffer stays the only source of sphere sizes. The primary-ray loop uses the same array, and its count is clamped with `min(int(camera.scene_info.x), NUM_BODIES)` so it can never index past `centers[]`.
3. Integrate into Stage 3 Phong shading:
   - Only cast a shadow ray when the point faces the light: `dot(normal, LIGHT_POS - hit_position) > 0.0`. Points on the night side are already ambient-only.
   - Pass the result into `shade_phong(..., shadowed)`. When it is `true`, diffuse and specular are dropped and `color = ambient`.

**Stage 4 Verification**:
- **Solar Eclipse**: Advance time until the Moon passes between Sun and Earth → a sharp dark circular shadow sweeps across Earth's sunlit side.
- **Lunar Eclipse**: Advance/reverse time until Earth passes between Sun and Moon → the Moon darkens completely to ambient brightness while inside Earth's shadow.
- **No Artifacts**: Zero self-shadowing speckles (acne) on Earth or Moon, and Sun never shadows either body.

**When the eclipses happen** (handy for the demo):
- Solar eclipse when `theta_moon = theta_earth_orbit + PI`, i.e. `(11/12) t = PI - 1.2 + 2πk`. The first one is at `t ≈ 2.12`.
- Lunar eclipse when `theta_moon = theta_earth_orbit`, i.e. `(11/12) t = 2π - 1.2 + 2πk`. The first one is at `t ≈ 5.55`.
- They repeat every `2π · 12/11 ≈ 6.85` time units. With `rotation_speed = 0.8`, that is about 8.6 s of holding Right Arrow, with the lunar eclipse about 4.3 s after each solar one.

---

### Stage 5: Bonus 2 — Orbital & Axial Tilts (4 pts) — done
**File**: `shaders/raytrace.glsl`

Implement the exact obliquity and inclination angles from the assignment's lunar orbit diagram (Cassini state):

| Parameter | Angle | Mathematical Transform | Geometric Result |
|---|---:|---|---|
| **Earth Axial Obliquity** | `23.44°` | `orients[1] = rotZ(-radians(23.44)) * rotY(theta_earth_spin);` | Earth's North Pole tilts `23.44°` toward `+X` (fixed in inertial space across the orbit → seasons). |
| **Lunar Orbital Inclination** | `5.14°` | `centers[2] = centers[1] + rotZ(radians(5.14)) * moon_offset;` | Lunar orbit plane tilts `+5.14°` relative to ecliptic (`X–Z`); orbit normal tilts `5.14°` toward `-X`. |
| **Lunar Axial Obliquity** | `1.54°` to ecliptic<br>`6.68°` to orbit | `orients[2] = rotZ(-radians(1.54)) * rotY(theta_moon + PI);` | Lunar North Pole tilts `1.54°` toward `+X`. The `+ PI` from Stage 2 stays, so the middle of `moon.jpg` still faces Earth. `angle(orbit_normal, lunar_axis) = 5.14° + 1.54° = 6.68°`. |

**Mathematical Proof of Angles**:
- Ecliptic normal: \(\hat{n}_{\text{ecl}} = (0, 1, 0)\)
- Earth spin axis: \(\hat{n}_{\text{earth}} = (\sin 23.44^\circ, \cos 23.44^\circ, 0) \implies \angle(\hat{n}_{\text{ecl}}, \hat{n}_{\text{earth}}) = 23.44^\circ\)
- Lunar orbit normal: \(\hat{n}_{\text{orb}} = (-\sin 5.14^\circ, \cos 5.14^\circ, 0) \implies \angle(\hat{n}_{\text{ecl}}, \hat{n}_{\text{orb}}) = 5.14^\circ\)
- Lunar spin axis: \(\hat{n}_{\text{moon}} = (\sin 1.54^\circ, \cos 1.54^\circ, 0) \implies \angle(\hat{n}_{\text{ecl}}, \hat{n}_{\text{moon}}) = 1.54^\circ\)
- Lunar obliquity to orbit plane:
  \[
  \hat{n}_{\text{orb}} \cdot \hat{n}_{\text{moon}} = -\sin(5.14^\circ)\sin(1.54^\circ) + \cos(5.14^\circ)\cos(1.54^\circ) = \cos(5.14^\circ + 1.54^\circ) = \cos(6.68^\circ)
  \]
- **Tidal locking preserved**: `rotY(theta_moon + PI)` is applied in the Moon's local spin frame. The orbit angle and the spin angle stay equal, so the same face stays toward Earth. The `+ PI` chooses that face: local `+X`, the middle of `moon.jpg`, points at Earth. The Stage 5 `rotZ(-1.54°)` adds the `±6.68°` latitudinal libration and does not remove the `+ PI`.

**Stage 5 Verification**:
- View Earth from the side along the ecliptic: North/South poles visibly tilt `23.44°`; over half an Earth orbit, illumination shifts from northern summer to southern summer.
- View the Moon's orbit edge-on: Moon clearly rises above (`+Y`) and dips below (`-Y`) the ecliptic plane by `5.14°`.
- Confirm both Bonus 1 eclipses still occur cleanly when the Moon passes between/behind Earth.

---

### Stage 6: Cleanup — done
**File**: `scripts/ray_tracer.gd`

1. `RenderingServer.create_local_rendering_device()` returns a device that Godot does not free for us. Without freeing it, every exit printed `WARNING: 3 ObjectDB instances were leaked at exit`. The end of `_exit_tree()` now calls `rd.free()` and sets `rd = null` after all RIDs are released.
2. `.gitignore` excludes `.godot/` (Godot's import cache, rebuilt automatically when the project is opened).

**Stage 6 Verification**: Run the main scene and close it. The console shows no leak warning and no errors. The frame rate stays at 60 FPS (V-Sync cap) at `1024×1024`.

---

## 5. Final Testing, Demo Prep & Submission Checklist

### Functional QA Checklist
- [x] All 4 spheres render with `sun.jpg`, `earth.jpg`, `moon.jpg`, and `background.jpg` (no checkerboard, no pink fallback `vec3(1,0,1)`).
- [x] Camera orbit (LMB), pan (RMB/MMB), and zoom (wheel) work smoothly; camera stays inside skybox.
- [x] Right Arrow advances all motions forward in lock-step; Left Arrow reverses cleanly.
- [x] Earth orbits Sun, Earth spins rapidly, Sun & Moon spin at matching rate, Moon stays tidally locked to Earth.
- [x] Point light at Sun's center illuminates Earth & Moon with Phong ambient + diffuse + specular; Sun and Skybox are unshaded.
- [x] **Bonus 1**: Solar eclipse shadow appears on Earth; lunar eclipse shadow darkens Moon; no shadow acne.
- [x] **Bonus 2**: Earth `23.44°` tilt, Moon `5.14°` orbital inclination, and Moon `1.54°`/`6.68°` axial tilt are accurate and demonstrable.

### TA Demo Preparation (MS 239 — 10 pts + 6 bonus)
Be ready to walk through:
1. Primary ray generation (`ndc`, aspect ratio, `tan(fov/2)`, camera basis) and ray-sphere quadratic intersection (including `-b + sqrt(disc)` for the skybox interior).
2. Local-space UV mapping (`transpose(R) * normal` → `sphere_uv`) and why it enables clean tilted axes and tidal locking.
3. Lock-step period relationships driven from the single push-constant `rotation_radians` variable.
4. Phong reflection math (`L`, `V`, `R = reflect(-L, N)`), material parameter differences between Earth and Moon, and why Sun/Skybox skip shading.
5. Shadow ray epsilon bias, skipping self/Sun/Skybox, and distance check `0 < t_hit < dist_to_light`.
6. The 3 tilt transforms (`-23.44°`, `+5.14°`, `-1.54°`) and why `5.14° + 1.54° = 6.68°`.

### Gradescope Submission Checklist
- [ ] Complete `DECLARARION AND REFLECTION.txt` thoroughly and honestly (**2 points**). *(Double-check whether Gradescope expects the provided filename spelling or `DECLARATION AND REFLECTION.txt`.)*
- [ ] Remove development-only files (such as this `PLAN.md`) if you want a clean submission archive.
- [ ] Package the complete Godot 4 project (`project.godot`, `icon.svg`, `scenes/`, `scripts/`, `shaders/`, `textures/`, and the Declaration & Reflection file) and test launching it from the unpacked archive before uploading.
