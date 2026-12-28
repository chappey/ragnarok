## 29 Math Library: `userspace/lib/math`

- **29.1 Scope:** Drop-in freestanding coverage for standard `math.h`, raymath-style 2D/3D linear algebra, geometric intersections, easing, PRNG, and noise (`abs`, `min`, `max`, `clamp` are Odin built-ins). Codecs needing bit-exact integer trig keep their own.
- **29.2 Accuracy:** Verified against 240-bit reference values: core transcendentals (`exp`, `exp2`, `log*`, `pow`, `sin`, `cos`, `cbrt`, `hypot`, `sqrt`) within <1 ULP for `f64`, others within 2.5 ULP; rounding, `mod`, `frexp`, and `ldexp` are exact.
- **29.3 Edge cases:** Full Payne-Hanek range reduction (`sin(1e300)` stays accurate); C-compatible NaN, infinity, and `-0` behavior.
- **29.4 Portability:** Uses only `+`, `-`, `*`, `/`, and `sqrt` so results are bit-identical across CPUs.
- **29.5 Odin types:** Uses native Odin array vectors, matrices, and quaternions (`a + b`, `a * b` applying `b` then `a`) instead of C-style `Vector2Add` wrappers.
- **29.6 Coordinate conventions:** Radians, CCW with +Y up (CW on screen with +Y down); cameras look along -Z into `[-1, 1]` NDC (matching classic OpenGL projection conventions).
- **29.7 Shapes:** Dimension-polymorphic 2D/3D primitives (a sphere is a center and a radius, and a circle in the plane; `Box` covers AABB; `draw.Rect` stays separate for integer pixels). Boundary touch counts as intersecting, except along the high edges of `polygon_contains`, and for a `sweep_box` that slides; rays return `t` in units of ray direction length.
- **29.8 `Random`:** Deterministic non-cryptographic PRNG for games only.
- **29.9 Citations:** Named algorithms cite the source actually consulted and note deviations.
- **29.10 Left out until needed:** Inverse hyperbolic functions, `erf`, `gamma`, and color spaces (`lib:draw`).

| File | Exports |
|---|---|
| `math.odin` | `trunc` `floor` `ceil` `round` `modf` `mod` `wrap` `wrap_between` `frexp` `ldexp` `floor_div` `ceil_div` `gcd` `is_nan` `is_inf` `is_finite` `is_close` `sign` `sign_bit` `copy_sign` `fract` `snap` `lerp` `unlerp` `remap` `smoothstep` `damp` `ping_pong` `radians` `degrees` `angle_difference` `lerp_angle` |
| `decimal.odin` | `from_decimal` `to_decimal` |
| `trigonometry.odin` | `sin` `cos` `tan` `sincos` `asin` `acos` `atan` `atan2` |
| `exponent.odin` | `sqrt` `cbrt` `hypot` `exp` `exp2` `expm1` `log` `log2` `log10` `log1p` `pow` `sinh` `cosh` `tanh` |
| `vector.odin` | `dot` `cross` `length` `length_squared` `distance` `distance_squared` `normalize` `clamp_length` `min_each` `max_each` `clamp_each` `abs_each` `rotate` `angle_of` `from_angle` `angle_between` `perpendicular` `project` `reject` `reflect` `refract` `orthonormalize` `move_towards` |
| `matrix.odin` | `transpose` `trace` `determinant` `inverse` `translation` `scaling` `rotation` `rotation_x` `rotation_y` `rotation_z` `compose` `decompose` `transform` `look_at` `frustum` `perspective` `orthographic` `project_point` `unproject_point` |
| `quaternion.odin` | `quaternion_from_axis` `quaternion_to_axis` `quaternion_from_euler` `quaternion_to_euler` `quaternion_from_matrix` `quaternion_from_axes` `quaternion_between` `nlerp` `slerp` |
| `curve.odin` | `bezier` `hermite` `catmull_rom` `b_spline` `ease_in` `ease_out` `ease_in_out` |
| `shape.odin` | `box_around` `box_center` `box_size` `box_grow` `box_union` `box_intersection`, `nearest_in_box` `nearest_on_segment` `nearest_in_triangle` `nearest_of_segments` `barycentric` `plane_through` `plane_distance` `line_side`, `box_contains` `sphere_contains` `triangle_contains` `polygon_contains`, `box_touches_box` `box_touches_sphere` `box_touches_segment` `sphere_touches_sphere` `sphere_touches_segment` `sphere_touches_triangle` `lines_cross` `segments_cross`, `ray_plane` `ray_sphere` `ray_box` `ray_triangle` `ray_segment` `sweep_box`, `frustum_planes` `frustum_touches_box` `frustum_touches_sphere` |
| `random.odin` | `random_next` `random_int` `random_unit` `random_float` `random_chance` `random_normal` `random_direction_2` `random_direction_3` `random_pick` `random_shuffle` `noise` |
