/* measured makeup gain = +17.96 dB (apply as p.makeup_dB or output gain) */
static const DynCurve fet_4to1_curve = {
  .n = 8,
  .in_db = {-60.0f,-37.0f,-36.0f,-35.0f,-33.0f,-31.0f,-25.0f,0.0f,},
  .gr_db = {0.00f,-0.00f,-0.22f,-0.65f,-1.75f,-3.04f,-7.45f,-27.61f,}
};
