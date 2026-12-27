class_name OceanCoastProfile
extends RefCounted

## Sea bed of a sandy coast from the distance seaward of its shoreline, so storm
## waves break far out and gradually: the equilibrium beach profile of Dean,
## h = A x^(2/3), deepening offshore to the open sea. The curve itself is in OceanCoastKernels.
const DEAN_A := 0.15
## Steepest beach kept at the waterline: a steeper host bed would leave a trench behind the profile.
const SHORE_SLOPE := 0.12
## Offshore ramp: extra depth per metre past DEEPEN_FROM_M, about 1:4 with the profile.
const DEEPEN_FROM_M := 55.0
const DEEPEN_SLOPE := 0.15
const DEEPEN_ROUND_M := 8.0
const MAX_DEPTH_M := 16.0
