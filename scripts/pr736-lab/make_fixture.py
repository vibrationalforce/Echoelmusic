#!/usr/bin/env python3
"""Original procedural 150 BPM musical test material (NOT a real voice or a DSP render)."""
import argparse, math, random, struct, wave
from pathlib import Path
PI2=2*math.pi
def make(rate):
    # Four bars of broken-beat music with eight beats of silence for the effect tail.
    active=6.4; tail=6.0; count=round(rate*(active+tail))
    n=round(rate*active)
    rng=random.Random(736)
    tracks={k:([0.0]*count,[0.0]*count) for k in ('vocal','drums','bass','keys','mix')}
    def add(stem, start, duration, synthesizer, pan=0.0):
        l,r=tracks[stem]; i0=round(start*rate); length=min(round(duration*rate),n-i0)
        lpan=math.sqrt((1-pan)*.5); rpan=math.sqrt((1+pan)*.5)
        for i in range(max(0,length)):
            x=synthesizer(i/rate,duration)
            l[i0+i]+=lpan*x; r[i0+i]+=rpan*x
    def env(t,d,a=.009,b=.055):
        return min(1.0,t/a,max(0,(d-t)/b))
    # Original simple melodic call/response, variable syllable length, pitch drift, aspirated
    # onsets and sibilance. This is a formant-like synthetic lead, not a human singing take.
    phrases=[(0.0,.29,220,'s'),(.4,.36,247,'a'),(.8,.62,261.63,'sh'),(1.6,.30,293.66,'t'),
             (2.0,.45,261.63,'s'),(2.6,.43,220,'a'),(3.2,.3,196,'sh'),(3.6,.56,220,'s'),
             (4.4,.33,247,'t'),(4.8,.53,293.66,'a'),(5.5,.67,261.63,'s')]
    for j,(start,dur,f,consonant) in enumerate(phrases):
        def voice(t,d,f=f,j=j,consonant=consonant):
            phase=PI2*f*t+.22*math.sin(PI2*5.2*t)+.06*math.sin(PI2*11*t)
            formants=(650,1300,2600) if j%3==0 else ((450,1900,2700) if j%3==1 else (350,900,2400))
            h=0.0
            for k in range(1,13):
                amp=(.18+sum(math.exp(-((k*f-fm)/bw)**2) for fm,bw in zip(formants,(260,420,650))))/(k**.75)
                h+=amp*math.sin(k*phase)
            noise=(rng.random()*2-1)
            consonant_env=math.exp(-t/0.019) if consonant!='a' else 0
            return (.15*h*env(t,d,.035,.075)+.095*noise*consonant_env*min(t/.004,1))*(.72+.23*(j%3))
        add('vocal',start,dur,voice)
    for bar in range(4):
        base=bar*1.6
        for offset in (0,.6,1.0 if bar%2==0 else 1.2):
            def kick(t,d): return .7*math.sin(PI2*(47*t+46*.038*(1-math.exp(-t/.038))))*math.exp(-t/0.075)*min(1,t/.001)
            add('drums',base+offset,.23,kick)
        for offset in (.4,1.2):
            def snare(t,d): return (.34*(rng.random()*2-1)+.14*math.sin(PI2*178*t))*math.exp(-t/.048)*min(t/.001,1)
            add('drums',base+offset,.18,snare,.07)
        prev=[0.0]
        for j in range(8):
            def hat(t,d):
                v=rng.random()*2-1; y=v-prev[0];prev[0]=v
                return .12*y*math.exp(-t/.021)*min(t/.001,1)
            add('drums',base+j*.2+(0.014 if j%2 else 0),.09,hat,(-.42 if j%2 else .42))
        root=(55,48.999,65.406,49)[bar]
        for offset,dur,mult in ((0,.27,1),(.4,.33,1),(.85,.18,2),(1.2,.28,1)):
            def bass(t,d,f=root*mult): return .45*(math.sin(PI2*f*t)+.23*math.sin(PI2*2*f*t)+.11*math.sin(PI2*3*f*t))*env(t,d,.009,.038)
            add('bass',base+offset,dur,bass)
        for k,mult in enumerate((4,4*1.189207,4*1.498307)):
            def keys(t,d,f=root*mult): return .22*(math.sin(PI2*f*t)+.25*math.sin(PI2*2*f*t+.15)+.09*math.sin(PI2*3*f*t))*math.exp(-t/.22)*env(t,d,.005,.045)
            add('keys',base+.2+k*.2,.75,keys,(-.65,0,.65)[k])
    ml,mr=tracks['mix']
    for stem,g in [('vocal',.72),('drums',.88),('bass',.72),('keys',.67)]:
        l,r=tracks[stem]
        # individually normalized later; preserve original balance here
        for i in range(n): ml[i]+=g*l[i];mr[i]+=g*r[i]
    for k,(l,r) in tracks.items():
        peak=max(max(map(abs,l)),max(map(abs,r)))
        g=10**(-12/20)/peak
        yield k,l,r,g
def write(path,rate,l,r,g):
    # Signed PCM24, deliberately no dither on a deterministic measurement fixture.
    b=bytearray()
    for a,c in zip(l,r):
        for v in (a,c):
            q=round(v*g*8388607)
            b.extend((q & 0xFFFFFF).to_bytes(3,'little'))
    with wave.open(str(path),'wb') as w:
        w.setnchannels(2);w.setsampwidth(3);w.setframerate(rate);w.writeframes(b)
if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('output',type=Path);p.add_argument('--rates',nargs='+',type=int,default=[44100,48000]);a=p.parse_args()
    a.output.mkdir(parents=True,exist_ok=True)
    for rate in a.rates:
        for stem,l,r,g in make(rate):
            write(a.output/f'{rate}-{stem}.wav',rate,l,r,g)
