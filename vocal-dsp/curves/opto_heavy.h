/* measured makeup gain = +5.62 dB (apply as p.makeup_dB or output gain) */
static const DynCurve opto_heavy_curve = {
  .n = 9,
  .in_db = {-60.0f,-41.0f,-39.0f,-37.0f,-34.0f,-31.0f,-12.0f,-6.0f,0.0f,},
  .gr_db = {0.00f,-0.06f,-0.42f,-1.27f,-3.14f,-5.35f,-20.62f,-25.19f,-29.51f,}
};
