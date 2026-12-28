/* measured makeup gain = +5.62 dB (apply as p.makeup_dB or output gain) */
static const DynCurve opto_limit_curve = {
  .n = 12,
  .in_db = {-60.0f,-26.0f,-24.0f,-23.0f,-22.0f,-20.0f,-18.0f,-15.0f,-12.0f,-8.0f,-4.0f,0.0f,},
  .gr_db = {0.00f,-0.01f,-0.16f,-0.38f,-0.74f,-1.78f,-3.11f,-5.42f,-7.93f,-11.47f,-15.16f,-19.03f,}
};
