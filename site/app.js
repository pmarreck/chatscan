const q = selector => document.querySelector(selector)
const turns = JSON.parse(q('#turns').textContent)
const input = q('#words')
const choices = document.querySelectorAll('[data-query]')
const list = q('#context')
let terminal, index, hits, selected, radius

// @big_o {"function":"app::draw","id":"orbit_draw","n":"visible turns (7 max)","work":"rendered messages","model":"O(n)"}
function draw() {
  const anchor = turns.findIndex(t => t.line===hits[selected])
  list.replaceChildren()
  q('#position').textContent = hits.length ? (selected+1)+' / '+hits.length : '0 matches'
  q('#next').disabled = hits.length<2
  q('#more').disabled = !hits.length
  q('#more').textContent = radius===1 ? 'More context' : 'Less context'
  q('#location').textContent = hits.length ? 'rollout-orbit.jsonl:'+hits[selected] : 'Try “receipt” or “timeout”.'
  if (anchor<0) return
  for (const t of turns.slice(Math.max(0,anchor-radius),anchor+radius+1)) {
    const row = document.createElement('li')
    const speaker = document.createElement('b')
    speaker.textContent = t.role+' · L'+t.line
    if (t.line===hits[selected]) {
      row.className='hit'
      speaker.textContent+=' · MATCH'
    }
    row.append(speaker,t.text)
    list.append(row)
  }
}

// @big_o {"function":"app::run","id":"orbit_run","n":"query characters (48 max)","work":"word parsing and fixed fixture render","model":"O(n)"}
function run(raw) {
  const result = lookup(index,raw)
  const error = result===null
  q('#error').textContent = error ? 'Enter up to 48 letters, digits or spaces.' : ''
  if (error) {
    terminal?.('', 'Use words or digits.')
    return
  }
  input.value=raw.trim()
  hits=result
  selected=0
  radius=1
  for(const button of choices) button.setAttribute('aria-pressed',button.dataset.query===input.value)
  draw()
  terminal?.(input.value,hits.length ? 'orbit:'+hits.join(', ') : 'No matches')
}

async function start() {
  const bytes = Uint8Array.from(atob(q('#wasm').textContent), c => c.charCodeAt(0))
  const sqlite = await sqlite3InitModule({wasmBinary:bytes})
  index = openIndex(sqlite,turns)
  const reset = () => run(choices[0].dataset.query)
  q('form').onsubmit = e => { e.preventDefault(); run(input.value) }
  q('#next').onclick = () => { selected=(selected+1)%hits.length; draw() }
  q('#more').onclick = () => { radius=radius===1 ? turns.length : 1; draw() }
  q('#reset').onclick = reset
  for (const button of choices) button.onclick = () => run(button.dataset.query)
  q('#controls').hidden=false
  q('#actions').hidden=false
  q('#state').textContent='SQLite · WASM'
  reset()
  try {
    terminal = await connect(q('#tty'),run)
    q('#prompt').hidden=false
    terminal(input.value,'orbit:'+hits.join(', '))
  } catch {
    q('#tty').hidden=true
    q('#state').textContent='SQLite · form only'
  }
}
window.runtime = start().catch(() => {
  q('#state').textContent='Static example · WebAssembly unavailable'
  q('#controls').hidden=q('#actions').hidden=true
})
