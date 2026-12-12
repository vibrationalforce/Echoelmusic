/// Metal counterpart of FractalRenderer. Compiled and read back by a separate
/// Apple-only test; the audio thread never compiles or submits GPU work.
public enum FractalMetalProgram {
    public static let kernelName = "echoel_fractal"
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;
    float wrap2(float x) { return x - 2.0f*floor(x/2.0f)-1.0f; }
    float distanceField(float3 p, float4 s) {
        int detail = clamp(int(s.w),2,10);
        if (s.x < 0.5f) {
            float3 z=p; float derivative=1.0f, r=length(p);
            for(int i=0;i<detail;++i) {
                r=length(z); if(r>4.0f) break; if(r<1e-12f) return 0.0f;
                float theta=acos(clamp(z.z/r,-1.0f,1.0f))*s.y;
                float phi=atan2(z.y,z.x)*s.y;
                derivative=pow(r,s.y-1.0f)*s.y*derivative+1.0f;
                z=pow(r,s.y)*float3(sin(theta)*cos(phi),sin(theta)*sin(phi),cos(theta))+p;
            }
            r=length(z);
            return r>1.0f && isfinite(r) && isfinite(derivative) && derivative>0.0f ? max(0.0f,0.5f*log(r)*r/derivative) : 0.0f;
        }
        if (s.x < 1.5f) {
            float3 q=abs(p)-1.0f;
            float d=length(max(q,float3(0)))+min(max(q.x,max(q.y,q.z)),0.0f), scale=1.0f;
            for(int i=0;i<min(detail,6);++i) {
                float3 a=float3(wrap2(p.x*scale),wrap2(p.y*scale),wrap2(p.z*scale));
                scale*=3.0f;
                float3 r=abs(1.0f-3.0f*abs(a));
                d=max(d,(min(max(r.x,r.y),min(max(r.y,r.z),max(r.z,r.x)))-1.0f)/scale);
            }
            return d;
        }
        float3 q=p; float d=10.0f,scale=1.0f;
        for(int i=0;i<min(detail,8);++i) {
            d=min(d,(length(float2(length(q.xz)-0.65f,q.y))-0.15f)/scale);
            q=q.yzx*1.75f; scale*=1.75f;
        }
        return d;
    }
    float3 unitSafe(float3 p) { return p/max(length(p),1e-12f); }
    kernel void echoel_fractal(constant float4* w [[buffer(0)]],device float4* pixels [[buffer(1)]],
                               uint2 id [[thread_position_in_grid]]) {
        uint width=uint(w[5].x),height=uint(w[5].y);
        if(id.x>=width||id.y>=height) return;
        float x=((float(id.x)+0.5f)/float(width)*2.0f-1.0f)*w[3].w;
        float y=1.0f-(float(id.y)+0.5f)/float(height)*2.0f;
        float3 dir=unitSafe(w[1].xyz+w[1].w*(x*w[2].xyz+y*w[3].xyz));
        float epsilon=w[2].w,t=0.0f;
        float4 result=float4(0.012f,0.018f,0.03f,0.0f);
        for(int step=0;step<96;++step) {
            float3 p=w[0].xyz+dir*t;
            float d=distanceField(p,w[4]);
            if(!isfinite(d)) break;
            if(d<epsilon) {
                float e=epsilon*2.0f;
                float3 dx=float3(e,0,0),dy=float3(0,e,0),dz=float3(0,0,e);
                float3 n=unitSafe(float3(distanceField(p+dx,w[4])-distanceField(p-dx,w[4]),
                    distanceField(p+dy,w[4])-distanceField(p-dy,w[4]),distanceField(p+dz,w[4])-distanceField(p-dz,w[4])));
                float light=0.18f+0.72f*max(0.0f,dot(n,unitSafe(float3(-0.4f,0.8f,0.6f))));
                float phase=6.283185307f*(w[4].z+0.16f*length(p));
                float3 colour=0.52f+0.38f*cos(phase+float3(0,2.1f,4.2f));
                result=float4(clamp(colour*light,0.0f,1.0f),1.0f); break;
            }
            t+=max(epsilon*0.5f,min(0.35f,d*0.65f)); if(t>10.0f) break;
        }
        pixels[id.y*width+id.x]=result;
    }
    """
}
