// Fixed German sandbox pilot. The object store must verify SHA-256 on upload.
// A bounded prefix suffices for ordinary PCM WAV. Reject unsupported layouts.
import {hex} from './rights.mjs'

export const terms = Object.freeze({
  revision:'de-wav-test-1',
  licence:'Testlizenz für privates Hören. Keine Weitergabe, Bearbeitung, Synchronisation oder öffentliche Nutzung eingeräumt. Gesetzliche Rechte bleiben unberührt.',
  immediate:'Ich stimme im Test ausdrücklich zu, dass die Bereitstellung vor Ablauf der Widerrufsfrist beginnt.',
  loss:'Ich bestätige im Test meine Kenntnis, dass mein Widerrufsrecht mit Beginn der Vertragserfüllung erlischt.'
})

export function matches(file,p) {
  return file?.size===p.bytes && !!file.checksums?.sha256 && hex(file.checksums.sha256)===p.sha256
}

export function stereo(buffer,size) {
  const view=new DataView(buffer)
  const tag=i=>String.fromCharCode(...new Uint8Array(buffer,i,4))
  const u32=i=>view.getUint32(i,true), u16=i=>view.getUint16(i,true)
  if (buffer.byteLength<44 || tag(0)!=='RIFF' || u32(4)!==size-8 || tag(8)!=='WAVE') return false
  let frame=0
  for(let i=12;i+8<=buffer.byteLength;){
    const type=tag(i), n=u32(i+4), data=i+8
    if (data+n>size) return false
    if (type==='data') return frame>0 && n>0 && n%frame===0 && data+n===size
    if (type==='fmt ') {
      if (frame || n!==16 || data+16>buffer.byteLength || u16(data)!==1 || u16(data+2)!==2) return false
      const hz=u32(data+4), bits=u16(data+14)
      frame=bits/4
      if (![16,24,32].includes(bits) || hz===0 || u16(data+12)!==frame || u32(data+8)!==hz*frame) return false
    }
    i=data+n+(n%2)
  }
  return false
}

export async function inspectAudio(bucket,p) {
  if (!matches(await bucket.head(p.sha256),p)) throw Error('asset checksum unavailable')
  const length=Math.min(p.bytes,65536)
  const part=await bucket.get(p.sha256,{range:{offset:0,length}})
  if (!matches(part,p) || part.range?.length!==length || part.range.offset!==0 ||
      !stereo(await part.arrayBuffer(),p.bytes)) throw Error('unsupported stereo WAV')
}
