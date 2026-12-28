/* measured makeup gain = +5.62 dB (apply as p.makeup_dB or output gain) */
static const DynCurve opto_light_curve = {
  .n = 7,
  .in_db = {-60.0f,-11.0f,-9.0f,-8.0f,-6.0f,-3.0f,0.0f,},
  .gr_db = {0.00f,-0.05f,-0.46f,-0.80f,-1.78f,-3.75f,-6.00f,}
};
