// Compiles a program or runs one, away from the page. The page uses one of these for
// compiling, which stays, and a new one for each run, so that it can stop it.
const version = location.search;
const get = async name => {
  const file = await fetch(name + version);
  if (!file.ok) throw new Error(`${name} isn't there`);
  return file;
};

const largest_output = 1000000;
let compiler;

const compile = async ({ id, files }) => {
  const { load_compiler } = await import('../std/omen.js' + version);
  try {
    compiler ??= await load_compiler(get('../std/compiler.wasm'));
  } catch {
    return postMessage({ id, problem: "The compiler didn't load." });
  }
  postMessage({ id, is_loaded: true });
  try { postMessage({ id, ...await compiler.compile(files) }); } catch (problem) { postMessage({ id, problem: problem.message }); }
};

const start = async program => {
  const { run } = await import('../std/omen.js' + version);
  let size = 0, count = 0, waiting = '', kind = '', last = 0;
  const send = () => { if (waiting) postMessage({ text: waiting, kind }); waiting = ''; last = performance.now(); };
  const print = (text, stream) => {
    if (size > largest_output) throw new Error('It printed too much, so it was stopped.');
    size += text.length;
    if (stream !== kind) send();
    kind = stream;
    waiting += text;
    // At once at first, and then not more often than anyone can see.
    if (++count < 1000 || performance.now() - last > 16) send();
  };
  const from = performance.now();
  try {
    const code = await run(program, { print });
    send();
    postMessage({ code, time: performance.now() - from });
  } catch (problem) {
    send();
    postMessage({ problem: problem.message });
  }
};

onmessage = ({ data }) => { if (data.program) start(data.program); else compile(data); };
