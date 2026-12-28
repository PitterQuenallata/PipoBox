/* measured makeup gain = +17.96 dB (apply as p.makeup_dB or output gain) */
static const DynCurve fet_12to1_curve = {
  .n = 6,
  .in_db = {-60.0f,-32.0f,-31.0f,-28.0f,-23.0f,0.0f,},
  .gr_db = {0.00f,-0.01f,-0.25f,-2.67f,-7.13f,-28.31f,}
};
