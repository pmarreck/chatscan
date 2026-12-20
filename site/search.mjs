// The browser has exactly one read-only session, no service or persistent VFS.
// @big_o {"function":"search::openIndex","id":"orbit_index","n":"visible text bytes","work":"FTS inserts and tokenization","model":"O(n)"}
export function openIndex(sqlite, turns) {
  const db = new sqlite.oo1.DB(':memory:')
  db.exec('CREATE VIRTUAL TABLE messages_fts USING fts5(content)')
  for (const turn of turns) {
    db.exec({sql:'INSERT INTO messages_fts(rowid, content) VALUES (?,?)', bind:[turn.line, turn.text]})
  }
  db.exec('PRAGMA query_only = ON')
  return db
}

// Match the restricted word-query path in src/search.zig, including fallbacks.
// @big_o {"function":"search::lookup","id":"orbit_lookup","n":"query bytes (48 max)","work":"word processing and bounded SQLite probes on seven turns","model":"O(n)"}
export function lookup(db, input) {
  if (input.length > 48 || !/^[a-z0-9 ]+$/i.test(input) || !input.trim()) return null
  const text = input.trim()
  const terms = text.split(/ +/).filter(word => word.length >= 2)
  const quoted = (terms.length ? terms : [text]).map(word => '"' + word + '"')
  for (const op of quoted.length > 1 ? [' AND ', ' OR '] : [' AND ']) {
    const hits = db.selectValues('SELECT rowid FROM messages_fts WHERE messages_fts MATCH ? ORDER BY bm25(messages_fts, 1.0), rowid', [quoted.join(op)])
    if (hits.length) return hits
  }
  return db.selectValues('SELECT rowid FROM messages_fts WHERE content LIKE ? ORDER BY rowid', ['%' + text + '%'])
}
