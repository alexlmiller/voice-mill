// Exercise the actual capture page with simulated microphone and audio events.
import {readFileSync} from 'node:fs'
import {runInNewContext} from 'node:vm'
import assert from 'node:assert/strict'
const path = "Keyboard/MicrophoneCapture.html"
const source = readFileSync(path,'utf8').split('<script>')[1].split('</script>')[0]
const openings=[],messages=[],processors=[],contexts=[]
let resume, closeWait, rejectShort = false
const harness = {
  btoa, performance,
  webkit:{messageHandlers:{capture:{postMessage: msg=>messages.push(msg)}}},
  navigator:{mediaDevices:{
    getUserMedia: () => new Promise((resolve,reject)=>openings.push({resolve,reject})),
    enumerateDevices: async ()=>[]
  }},
  AudioContext:class {
    constructor(){contexts.push(this)}
    sampleRate=48000
    resume(){return resume || Promise.resolve()}
    createMediaStreamSource(){return {connect(){},disconnect(){}}}
    createScriptProcessor(bufferSize){
      if (rejectShort && bufferSize === 1024) throw new Error('unsupported')
      const p={bufferSize,connect(){},disconnect(){}}; processors.push(p); return p
    }
    close(){return closeWait || Promise.resolve()}
  }
}
const tick=()=>new Promise(resolve=>setImmediate(resolve))
const mic=()=>{
  const track={stops:0,stop(){this.stops++}}
  return {track,getTracks:()=>[track],getAudioTracks:()=>[track]}
}
runInNewContext(source,harness)
async function start(id, device=null, short=false){
  const done=harness.startCapture(device,id,short)
  await tick()
  assert.equal(openings.length,1)
  return {done,...openings.shift()}
}
const sent=id=>messages.filter(m=>m.id===id).map(m=>m.type)
assert.equal(openings.length,0)
assert.deepEqual(messages.map(m=>m.type),['ready'])
const before=await start('before')
await harness.cancelCapture()
const after=await start('after')
const old=mic(),live=mic()
after.resolve(live)
await after.done
before.resolve(old)
await before.done
assert.equal(old.track.stops,1)
assert.equal(live.track.stops,0)
assert.deepEqual(sent('before'),[])
assert.deepEqual(sent('after'),['started'])
const callback=processors.at(-1).onaudioprocess
const event={inputBuffer:{getChannelData:()=>new Float32Array([1,2,3])}}
callback(event)
let finishClose
closeWait = new Promise(resolve=>{finishClose=resolve})
const stopping=harness.stopCapture()
assert.equal(live.track.stops,1)
assert.deepEqual(sent('after'),['started','audio','stopped'])
finishClose()
await stopping
closeWait=null
assert.deepEqual(sent('after'),['started','audio','stopped'])
const canceled=await start('canceled','preferred')
await harness.cancelCapture()
canceled.reject({name:'OverconstrainedError'})
await canceled.done
assert.equal(openings.length,0)
assert.deepEqual(sent('canceled'),[])
let resolveResume
resume=new Promise(resolve=>{resolveResume=resolve})
const slow=await start('slow')
const slowInput=mic()
slow.resolve(slowInput)
await tick()
await harness.cancelCapture()
resolveResume()
await slow.done
assert.equal(slowInput.track.stops,1)
assert.deepEqual(sent('slow'),[])
resume=null
const interruption=await start('interruption')
const other=mic()
interruption.resolve(other)
await interruption.done
callback(event)
live.track.onended()
await live.track.onmute()
assert.deepEqual(sent('after'),['started','audio','stopped'])
assert.equal(other.track.stops,0)
await other.track.onmute()
assert.equal(other.track.stops,1)
assert.deepEqual(sent('interruption'),['started','interrupted'])
const busy=await start('busy')
const b=mic()
b.track.muted=true
busy.resolve(b)
await busy.done
assert.deepEqual(sent('busy'),['busy'])
assert.equal(b.track.stops,1)
for (const [id, short, reject, size] of [
  ['small', true, false, 1024], ['unsupported', true, true, 2048], ['ordinary', false, false, 2048]
]) {
  rejectShort = reject
  const trial=await start(id,null,short)
  const track=mic()
  trial.resolve(track)
  await trial.done
  const setup=messages.at(-1)
  assert.equal(setup.id,id)
  assert.equal(setup.frames,size)
  assert.equal(setup.sampleRate,48000)
  assert.ok(setup.openMS>=0 && setup.setupMS>=0)
  processors.at(-1).onaudioprocess(event)
  await harness.stopCapture()
  assert.equal(track.track.stops,1)
  assert.equal(contexts.at(-1).onstatechange,null)
  assert.deepEqual(sent(id),['started','audio','stopped'])
}
console.log('Speak packet sizes, timing, fallback and normal capture passed')
console.log('Passed: idle, cancellation during open, restart, audio, stop, canceled route retry, canceled resume, stale callbacks, interruption, busy')
