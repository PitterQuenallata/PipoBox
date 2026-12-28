/* measured makeup gain = +5.62 dB (apply as p.makeup_dB or output gain) */
static const DynCurve opto_medium_curve = {
  .n = 10,
  .in_db = {-60.0f,-26.0f,-24.0f,-23.0f,-22.0f,-20.0f,-18.0f,-16.0f,-11.0f,0.0f,},
  .gr_db = {0.00f,-0.00f,-0.13f,-0.32f,-0.64f,-1.60f,-2.87f,-4.30f,-8.19f,-17.12f,}
};
