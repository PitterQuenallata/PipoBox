/* measured makeup gain = +17.96 dB (apply as p.makeup_dB or output gain) */
static const DynCurve fet_20to1_curve = {
  .n = 6,
  .in_db = {-60.0f,-30.0f,-29.0f,-27.0f,-22.0f,0.0f,},
  .gr_db = {0.00f,-0.01f,-0.30f,-2.05f,-6.73f,-27.80f,}
};
