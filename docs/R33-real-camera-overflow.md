# R33 — remove the artificial camera-only UI-boundary crop

A real camera ray inside the optical band was previously discarded when
lens distortion mapped it outside Flutter's finite eye UI texture.
That early black return affected both production eye shaders. The physical
lens mask and the valid-camera-ray boundary are different constraints.

The patch samples actual camera color at valid, forward, in-range source
UVs even beyond the old UI extent. It retains the optical-band clip and
old world/headlocked/overlay eligibility exactly, including the mask work
boundary. No UI geometry, camera/world focal length, scale, crop, invented
pixels, edge-clamping, extra pass or texture allocation was added. The
normal V1 app benefits; R32 tagged input's experimental default is unchanged.

Independent red/green test used actual EGL external textures with distinct
real source camera colors plus an opaque UI sentinel. On the old exact
base all base/mask-fallback/mask production shaders returned black for a
valid camera overflow ray; after the fix all three return the correct camera
color. Tested calibrated and legacy sampling, camera flip, invalid UV and
behind-camera rays, no-camera black, outside physical optical band black,
UI/overlay exclusion, interior UI, virtual privacy and all 60 existing
pose-strip readbacks. Root reran these tests successfully on R32 base.

Physical coverage and thermal load on Galaxy S21 FE are unverified.
The added valid camera samples are bounded to already rasterized optical
band pixels; some additional sampling work may affect thermal budget.
This removes a demonstrable software crop, not the optical/sensor FOV limit.
