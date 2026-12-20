import fs from 'node:fs'
import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'

const {out, revision, count} = process.env
const base = 'package/sqlite-wasm/jswasm/'
// @big_o {"function":"generate::read","id":"page_read","n":"input bytes","work":"bytes decoded","model":"O(n)"}
const read = path => fs.readFileSync(path, 'utf8')
// @big_o {"function":"generate::source","id":"page_source","n":"input bytes","work":"bytes decoded","model":"O(n)"}
const source = name => read(new URL(name, import.meta.url))
// @big_o {"function":"generate::escape","id":"page_escape","n":"text bytes","work":"escaped bytes","model":"O(n)"}
const escape = s => s.replaceAll('&','&amp;').replaceAll('<','&lt;')
// @big_o {"function":"generate::json","id":"page_json","n":"serialized bytes","work":"escaped bytes","model":"O(n)"}
const json = data => JSON.stringify(data).replaceAll('<','\\u003c')
const md = read('README.md')
const lead = md.split('\n\n')[2]
const example = md.split('\x60\x60\x60console\n')[1].split('\n\x60\x60\x60')[0]
const [command, output] = example.split('\n')
const filter = command.split(" | jq -r '")[1].slice(0,-1)
assert.equal(execFileSync('jq',['-r',filter,'hit.json'],{encoding:'utf8'}),output+'\n')
const turns = JSON.parse(read('window.json')).messages.map(({line, role, chunk}) => ({line,role,text:chunk.text}))
const initial = JSON.parse(read('hit.json')).results[0].locator.line
const anchor = turns.findIndex(t=>t.line===initial)
assert.ok(anchor>0 && anchor<turns.length-1)
const version = count > 0 && revision!=='unavailable' ? 'r'+count+'-'+revision.slice(0,6) : 'local preview'
const meta = {schema:1,kind:'guide',title:'chatscan',revision,language:'en',session:'orbit'}
const parts = {
  META:json(meta), VERSION:version, LEAD:escape(lead), DESCRIPTION:escape(lead.split('. ')[0]+'.'),
  EXAMPLE:escape(example), QUICK:escape(md.split('\x60\x60\x60bash\n')[1].split('\n\x60\x60\x60')[0]),
  MARK:encodeURIComponent(source('mark.svg')),
  LINE:initial,
  INITIAL:turns.slice(anchor-1,anchor+2).map(t=>
    '<li class="'+(t.line===initial?'hit':'')+'"><b>'+t.role+' · L'+t.line+'</b> '+escape(t.text)+'</li>').join(''),
  DATA:json(turns), SQLITE:read(base+'sqlite3.js'), WASM:fs.readFileSync(base+'sqlite3.wasm').toString('base64'),
  GHOSTTY:read('package/dist/ghostty-web.umd.cjs'), SEARCH:source('search.mjs').replaceAll('export function','function'),
  TERMINAL:source('terminal.js'), APP:source('app.js'),
  LICENSE:escape(['LICENSE','package/LICENSE','emscripten.txt'].map(read).join('\n\n'))
}
const html = source('page.html').replace(/@@([A-Z]+)@@/g, (_, k) => {
  assert.ok(Object.hasOwn(parts,k),k)
  return parts[k]
})
fs.writeFileSync(out+'/README.html', html)
fs.writeFileSync(out+'/index.html',html)
