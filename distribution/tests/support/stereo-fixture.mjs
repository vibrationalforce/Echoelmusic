export function syntheticWav() {
  // 100 ms stereo PCM at 48 kHz. No music or customer data.
  const length=4800*4, b=Buffer.alloc(44+length)
  b.write('RIFF'); b.writeUInt32LE(length+36,4); b.write('WAVEfmt ',8)
  b.writeUInt32LE(16,16); b.writeUInt16LE(1,20); b.writeUInt16LE(2,22)
  b.writeUInt32LE(48000,24); b.writeUInt32LE(192000,28)
  b.writeUInt16LE(4,32); b.writeUInt16LE(16,34)
  b.write('data',36); b.writeUInt32LE(length,40)
  for(let i=0;i<4800;i++){
    b.writeInt16LE(Math.round(512*Math.sin(Math.PI*i/120)),44+4*i)
    b.writeInt16LE(Math.round(512*Math.sin(Math.PI*i/80)),46+4*i)
  }
  return b
}
