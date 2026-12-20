import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {execFileSync} from 'node:child_process'
import {pathToFileURL} from 'node:url'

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
