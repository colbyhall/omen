// Compiles and runs examples away from the page, so that the page can stop them.

// The page adds this, so that all of them come from the same build.
const version = location.search;
const get = async name => {
  const file = await fetch(name + version);
  if (!file.ok) throw new Error(`${name} isn't there`);
  return file;
};

let loaded;
const largest_output = 100000;
class TooMuch extends Error {}

// An example is a test with a place in a file, or a whole program in `files`.
onmessage = async ({ data: { id, place, body, files, runs } }) => {
  const send = message => postMessage({ id, ...message });
  loaded ??= Promise.all([
    import('./omen.js' + version).then(async omen => ({ run: omen.run, ...await omen.load_compiler(get('compiler.wasm')) })),
    get('sources.json').then(file => file.json()),
  ]);
  let parts;
  try { parts = await loaded; } catch {
    loaded = undefined;
    return send({ problem: "The compiler didn't load." });
  }
  const [compiler, sources] = parts;
  send({ stage: 'loaded' });
  let text = '';
  try {
    const { program, mistakes } = await (files ? compiler.compile(files) : compiler.compile_example(sources, place, body));
    if (mistakes) return send({ mistakes });
    if (!program) return send({ problem: 'This page is older than its compiler. Load it again.' });
    if (!runs) return send({ is_right: true });
    send({ stage: 'compiled' });
    const from = performance.now();
    const code = await compiler.run(program, { print: more => {
      if (text.length > largest_output) throw new TooMuch('It printed too much, so it was stopped.');
      text += more;
    } });
    send({ text, code, time: performance.now() - from });
  } catch (problem) {
    send({ problem: problem.message, text });
  }
};
