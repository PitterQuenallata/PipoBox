/* measured makeup gain = +19.16 dB (apply as p.makeup_dB or output gain) */
static const DynCurve fet_smash_curve = {
  .n = 8,
  .in_db = {-60.0f,-32.0f,-31.0f,-30.0f,-28.0f,-21.0f,-15.0f,0.0f,},
  .gr_db = {0.00f,-0.01f,-0.35f,-1.03f,-2.64f,-8.91f,-14.49f,-28.89f,}
};
