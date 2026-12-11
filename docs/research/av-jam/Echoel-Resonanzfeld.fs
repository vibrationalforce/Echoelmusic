/*{
  "ISFVSN":"2",
  "DESCRIPTION":"Standing-wave instrument. The host's spectrum weights three plate modes. Phase and Mix are playable controls. Still holds the neutral field without audio modulation.",
  "CATEGORIES":["Generator","Audio Visualizer"],
  "INPUTS":[
    {"NAME":"spectrum","TYPE":"audioFFT","MAX":16,"LABEL":"Audio spectrum"},
    {"NAME":"phase","TYPE":"float","DEFAULT":0.0,"MIN":0.0,"MAX":1.0,"LABEL":"Phase"},
    {"NAME":"blend","TYPE":"float","DEFAULT":0.45,"MIN":0.0,"MAX":1.0,"LABEL":"Pattern mix"},
    {"NAME":"still","TYPE":"bool","DEFAULT":false,"LABEL":"Still field"}
  ]
}*/
float plate(vec2 p, float m, float n) {
    const float pi = 3.14159265;
    return cos(m*pi*p.x)*cos(n*pi*p.y) - cos(n*pi*p.x)*cos(m*pi*p.y);
}
void main() {
    vec2 p = (isf_FragNormCoord - 0.5) * vec2(RENDERSIZE.x / max(1.0,RENDERSIZE.y),1.0);
    vec3 bands = vec3(0.0);
    if (!still) {
        bands = clamp(vec3(IMG_NORM_PIXEL(spectrum,vec2(0.03125,0.5)).r,
                           IMG_NORM_PIXEL(spectrum,vec2(0.28125,0.5)).r,
                           IMG_NORM_PIXEL(spectrum,vec2(0.71875,0.5)).r),0.0,1.0);
    }
    float angle = 6.2831853 * phase;
    p = mat2(cos(angle),sin(angle),-sin(angle),cos(angle))*p;
    float field = (0.50+0.45*bands.x)*plate(p,2.0,3.0)
                + (0.08+0.36*blend+0.40*bands.y)*plate(p,3.0,5.0)
                + (0.05+0.30*bands.z)*plate(p,1.0,4.0);
    float ridge = 1.0-smoothstep(0.02,0.16,abs(field));
    vec3 tint = mix(vec3(0.12,0.49,0.47),vec3(0.55,0.38,0.20),blend);
    gl_FragColor = vec4(vec3(0.025,0.041,0.054) + ridge*tint,1.0);
}
