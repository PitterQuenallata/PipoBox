/* measured makeup gain = +17.96 dB (apply as p.makeup_dB or output gain) */
static const DynCurve fet_8to1_curve = {
  .n = 7,
  .in_db = {-60.0f,-34.0f,-33.0f,-32.0f,-30.0f,-25.0f,0.0f,},
  .gr_db = {0.00f,-0.00f,-0.14f,-0.72f,-2.19f,-6.31f,-28.38f,}
};
