// Run in a local browser on the lab or on the portable EchoelAI build.
async function checkLesson(){
  const wait=ms=>new Promise(r=>setTimeout(r,ms));
  const assert=(ok,what)=>{if(!ok)throw Error(what);};
  const assistant=!!document.querySelector('#request');
  const get=id=>document.getElementById(id);
  let page=window;
  if(assistant){
    for(const word of ['Atem','Wie moduliert meine Atmung den Filter?', 'breath','tiefpass']){
      get('request').value=word;get('request').dispatchEvent(new Event('input'));
      assert(get('choices').querySelector('button')?.dataset.task==='breathLab','search '+word);
    }
    get('choices').querySelector('button').click();
    const frame=document.querySelector('iframe');
    for(let i=0;i<60&&!frame.contentWindow.EchoelLab;i++)await wait(50);
    page=frame.contentWindow;
  }
  const doc=page.document, el=id=>doc.getElementById(id);
  const choose=(id,value)=>{el(id).value=value;el(id).dispatchEvent(new page.Event('change'));};
  const fits=()=>assert(doc.documentElement.scrollWidth<=page.innerWidth,'horizontal overflow');
  assert(page.EchoelSound&&page.EchoelLab,'missing scripts');
  assert(el('play').textContent==='Abspielen','no autoplay');
  fits();
  const shot=()=>el('figure').toDataURL();
  const initial=shot();
  for(const [i,expected] of ['+4,5 Pkt.','+18,0 Pkt.','+0,0 Pkt.'].entries()){
    doc.querySelectorAll('article button')[i].click();
    assert(el('offset').textContent===expected,'offset '+i);
    assert(doc.activeElement===el('play'),'keyboard focus '+i);
  }
  assert(el('hz').textContent==='220 Hz','signal loss');
  choose('source','hand');choose('mode','wide');
  assert(el('hz').textContent==='3520 Hz','wide');
  el('ab').click();assert(el('hz').textContent==='880 Hz','neutral');
  el('ab').click();
  el('try').click();assert(!el('decision').hidden,'visible trial');
  const first=shot();
  el('discard').click();assert(el('style').value==='shell','cancel');
  el('try').click();assert(shot()!==first,'different alternative');
  el('keep').click();assert(el('style').value!=='shell','keep');
  choose('style','deck');assert(shot()!==initial,'stack');
  el('reset').click();assert(shot()===initial,'reset');
  el('scroll').click();
  doc.querySelectorAll('article')[1].scrollIntoView({block:'center'});
  await wait(120);
  assert(doc.querySelectorAll('article')[1].getAttribute('aria-current')==='step','scroll');
  assert(el('play').textContent==='Abspielen','scroll cannot play');
  doc.querySelector('details').open=true;fits();
  if(page.DataTransfer){
    const selectFile=async(name,bytes)=>{
      const dt=new page.DataTransfer();dt.items.add(new page.File([bytes],name,{type:'audio/wav'}));
      el('file').files=dt.files;await el('file').onchange({target:el('file')});
    };
    await selectFile('audio.wav',page.EchoelWave.write(new page.Uint8Array(1228800)));
    const source=el('origin').textContent;
    assert(source.includes('audio.wav'),'local WAV');
    await selectFile('broken.wav',new page.Uint8Array(12));
    assert(el('origin').textContent===source&&el('fileStatus').textContent.includes('erhalten'),'failed replace');
    el('clear').click();
    assert(el('clear').disabled,'remove file');
  }
  if(assistant){
    get('back').click();
    assert(document.activeElement.dataset.task==='breathLab','return focus');
    assert(!document.querySelector('iframe'),'close playback frame');
  }
  return 'OK';
}
