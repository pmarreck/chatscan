import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {execFileSync} from 'node:child_process'
import {pathToFileURL} from 'node:url'
import {runInNewContext} from 'node:vm'

const md = readFileSync('README.md','utf8')
assert.match(md, /\x60{3}console\n\$ chatscan recall idempotency --session orbit/, 'Opening must demonstrate raw recall')
assert.ok(md.includes('orbit:5 user: Use one idempotency key per order, not per attempt.'))
assert.ok(process.env.SITE, 'Missing built interactive README')
const page = readFileSync(process.env.SITE + '/README.html','utf8')
assert.ok(page.includes(md.split('\x60\x60\x60console\n')[1].split('\n\x60\x60\x60')[0]))
// The pinned Emscripten runtime creates its own virtual /home/web_user.
const runtime = readFileSync('package/sqlite-wasm/jswasm/sqlite3.js','utf8')
assert.ok(page.includes(runtime))
assert.equal(/@@[A-Z]+@@|\/nix\/store\/|\/home\/|\/Users\//.test(page.replace(runtime,'')), false)
const turns = JSON.parse(page.split('id="turns" type="application/json">')[1].split('</script>')[0])
assert.deepEqual(turns.map(t=>t.line),[2,3,5,6,7,8,9])
assert.equal(page.includes('internal mirror'),false)
const {default:init} = await import(pathToFileURL('package/sqlite-wasm/jswasm/sqlite3-node.mjs'))
const {openIndex,lookup} = await import(pathToFileURL(process.env.SITE_SOURCE+'/search.mjs'))
const db = openIndex(await init(),turns)
for (const query of ['idempotency','cache','retry','retry payment','retry absent','time','mirror','receipt','missing']) {
  const {results} = JSON.parse(execFileSync('chatscan',['recall',query,'--session','orbit']))
  assert.deepEqual(lookup(db,query),results.map(row=>row.locator.line),query)
}
for (const invalid of ['',' ', 'a'.repeat(49), 'cache; date', '"']) assert.equal(lookup(db,invalid),null)
db.close()

// Window focus can change without moving focus out of the terminal.
const host = new EventTarget(), win = new EventTarget()
let active = true, inside = false
const options = {cursorBlink:false}
const connect = runInNewContext(readFileSync(process.env.SITE_SOURCE+'/terminal.js','utf8')+'\nconnect', {
  GhosttyWeb:{init(){}, Terminal:class {
    options = options
    open(){} resize(){} onData(){}
  }},
  ResizeObserver:class { observe(){} },
  matchMedia:()=>({matches:false}),
  document:{hasFocus:()=>active}, window:win
})
host.querySelector = ()=>null
host.style = {removeProperty(){}}
host.matches = selector=>selector===':focus-within' && inside
await connect(host,()=>{})
assert.equal(options.cursorBlink,false,'initially unfocused')
for (const [target,event,focused,within] of [
  [host,'focusin',true,true], [win,'blur',false,true], [win,'focus',true,true],
  [host,'focusout',true,false], [win,'blur',false,false], [win,'focus',true,false]
]) {
  active = focused
  inside = within
  target.dispatchEvent(new Event(event))
  assert.equal(options.cursorBlink,focused && within,event)
}
assert.ok(/#tty\s*,\s*#tty textarea\s*\{\s*caret-color:\s*transparent\s*;?\s*\}/.test(page),'terminal-only caret rule')
assert.ok(/#tty\s*\{[^}]*position:\s*relative\b/.test(page),'anchor the keyboard input to the terminal')
