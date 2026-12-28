# `vocal-dsp` — Clean C11 Vocal DSP Reference Library

Header-only C11 library with **zero external dependencies** (standard C + `<math.h>`).
All code is original, clean-room DSP written for audio application development.
The lookup tables in `curves/` are black-box sine-sweep static transfer curves
(no third-party source code, binaries, or proprietary data files are included).

## Contents

| Header | Purpose | Key entry points |
|---|---|---|
| [`dynamics.h`](dynamics.h) | Program-dependent vocal compressor (opto & FET styles) | `dyn_prepare`, `dyn_process`, `dyn_process_stereo`, `dyn_preset_opto_measured`, `dyn_preset_fet_measured`, `dyn_curve_lerp_gr`, `dyn_fet_attack_ms`, `dyn_fet_release_ms` |
| [`time_align.h`](time_align.h) | Time-only vocal alignment (banded DTW + WSOLA) | `ta_defaults`, `ta_align_time` |
| [`cleanup.h`](cleanup.h) | Lightweight vocal cleanup primitives | `deplosive_init`, `deplosive_process`, `declick_buffer`, `debleed_init`, `debleed_process`, `debreath_buffer` |
| `curves/` | Static gain-reduction transfer curves (`DynCurve`) | `opto_light.h`, `opto_medium.h`, `opto_limit.h`, `opto_heavy.h`, `fet_4to1.h`, `fet_8to1.h`, `fet_12to1.h`, `fet_20to1.h`, `fet_smash.h` |

## Minimal Usage

```c
#include "dynamics.h"
#include "curves/fet_4to1.h"
#include "curves/opto_medium.h"

DynParams p_fet  = dyn_preset_fet_measured (&fet_4to1_curve, 0);
DynParams p_opto = dyn_preset_opto_measured (&opto_medium_curve);

DynState s_fet, s_opto;
dyn_prepare (&s_fet,  &p_fet,  48000.0f);
dyn_prepare (&s_opto, &p_opto, 48000.0f);

for (int i = 0; i < n_samples; i++) {
    float v = dyn_process (&s_fet, &p_fet, in[i]);
    out[i]  = dyn_process (&s_opto, &p_opto, v);
}
```

## Build & Check

```sh
cc -O2 -std=c11 -Wall -Wextra -Werror your_app.c -lm -o your_app
```

