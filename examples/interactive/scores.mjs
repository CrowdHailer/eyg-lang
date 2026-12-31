// Run with Bun. Count only the code that changes between approaches.
export const variants = ['base', 'elm', 'signals', 'csp', 'actors', 'promises', 'rtic', 'pubsub', 'join', 'stm'];

export async function measure(name) {
  const text = await Bun.file(`${import.meta.dir}/${name}.eyg`).text();
  const lines = text.split('\n').filter(line => line.trim() && !line.trim().startsWith('//'));
  const code = lines.join('\n').replace(/"(?:[^"\\]|\\.)*"/g, '');
  const count = pattern => (code.match(pattern) ?? []).length;
  const matches = count(/\bmatch\b/g);
  const folds = count(/!(?:fix|list_fold)\b/g);
  const handlers = count(/\bhandle\b/g);
  return { name, lines: lines.length, matches, folds, handlers, complexity: 1 + matches + folds + handlers };
}

if (import.meta.main) console.table(await Promise.all([...variants, 'viewer'].map(measure)));
