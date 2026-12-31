// The sandbox page. worker.js compiles and runs the program, and the editor is the one of
// the docs.
const version = new URL(import.meta.url).search;
const { find_lines, make_area, paint } = await import('../std/editor.js' + version);

const path = 'main.omen';
const longest_load = 60000, longest_compile = 10000;
const find = selector => document.querySelector(selector);
const menu = find('select'), share = find('#share'), go = find('#run');
const says = find('[role=status]'), out = find('.out'), pre = find('.look'), numbers = find('.numbers');

// ---- The compiler ----

let compiler, count = 0;
const jobs = new Map();
const stop_compiler = problem => {
  compiler?.terminate();
  compiler = undefined;
  for (const done of jobs.values()) done({ problem });
};
const compile = files => new Promise(resolve => {
  if (!compiler) {
    compiler = new Worker('worker.js' + version, { type: 'module' });
    compiler.onerror = () => stop_compiler("The compiler didn't load.");
    compiler.onmessage = ({ data }) => jobs.get(data.id)?.(data);
  }
  const id = ++count;
  let timer;
  const wait = (time, problem) => { clearTimeout(timer); timer = setTimeout(stop_compiler, time, problem); };
  jobs.set(id, data => {
    if (data.is_loaded) { wait(longest_compile, 'This takes too long to compile.'); return; }
    clearTimeout(timer);
    jobs.delete(id);
    resolve(data);
  });
  wait(longest_load, "The compiler didn't load.");
  compiler.postMessage({ id, files });
});

// ---- The editor ----

let timer, turn = 0;
const area = make_area({ code: '', label: 'Code', has_tabs: true, on_run: () => run() });
pre.after(area);
const draw = wrong => {
  paint(pre, area.value, wrong);
  numbers.textContent = Array.from({ length: area.value.split('\n').length }, (_, i) => i + 1).join('\n');
};

// Text of one kind goes into one element. That is what the program prints to stderr, or
// everything else.
const add = (text, kind) => {
  const is_at_end = out.scrollHeight - out.scrollTop - out.clientHeight < 30;
  if (out.lastChild?.className !== kind) out.append(Object.assign(document.createElement('span'), { className: kind }));
  out.lastChild.append(text);
  if (is_at_end) out.scrollTop = out.scrollHeight;
};
const show = (text, is_wrong) => {
  out.replaceChildren();
  out.classList.toggle('wrong', is_wrong);
  if (text) add(text, 'err');
};
const show_mistakes = mistakes => {
  const { text, wrong } = find_lines(mistakes.map(mistake => mistake.text).join(''), area.value, path);
  draw(wrong);
  show(text, true);
  says.textContent = mistakes.length === 1 ? 'The compiler found a mistake.' : `The compiler found ${mistakes.length} mistakes.`;
};

// ---- Running ----

let program, clock;
const end = message => {
  program?.terminate();
  program = undefined;
  clearInterval(clock);
  go.textContent = 'Run';
  go.classList.remove('stop');
  says.textContent = message;
};
const in_words = time => time < 1000 ? `${Math.max(1, Math.round(time))} ms` : `${(time / 1000).toFixed(1)} s`;

const run = async () => {
  end('Compiling…');
  clearTimeout(timer);
  const now = ++turn;
  draw();
  show('', false);
  const result = await compile({ [path]: area.value });
  if (now !== turn) return;
  if (result.mistakes) { show_mistakes(result.mistakes); return; }
  if (!result.program) { says.textContent = result.problem ?? 'There is no program.'; return; }

  says.textContent = 'Running…';
  go.textContent = 'Stop';
  go.classList.add('stop');
  const from = performance.now();
  clock = setInterval(() => { says.textContent = `Running for ${Math.round((performance.now() - from) / 1000)} s…`; }, 1000);
  program = new Worker('worker.js' + version, { type: 'module' });
  program.onerror = () => end("The program didn't start.");
  program.onmessage = ({ data }) => {
    if (data.text) { add(data.text, data.kind === 'stderr' ? 'err' : ''); return; }
    if (data.problem) { end(data.problem); return; }
    if (data.code === 0) {
      end(`Done, in ${in_words(data.time)}.${out.hasChildNodes() ? '' : ' It printed nothing.'}`);
      return;
    }
    end(`It stopped with exit code ${data.code}.`);
    out.classList.add('wrong');
    if (out.lastChild?.className !== 'err') return;
    const { text, wrong } = find_lines(out.lastChild.textContent, area.value, path);
    out.lastChild.textContent = text;
    // The code can be another one by now.
    if (now === turn) draw(wrong);
  };
  program.postMessage({ program: result.program });
};
go.onclick = () => { if (program) end('You stopped it.'); else run(); };

// Shows mistakes while the code is being changed, but leaves the output of a program alone.
const check = async () => {
  const now = turn;
  const result = await compile({ [path]: area.value });
  if (now !== turn || program) return;
  if (result.mistakes) { show_mistakes(result.mistakes); return; }
  draw();
  if (out.classList.contains('wrong')) show('', false);
  says.textContent = result.problem ?? 'No mistakes.';
};

// ---- Which program it is ----

// The browser keeps what someone wrote, and what they wrote before that.
const read = name => { try { return localStorage.getItem(`omen-${name}`); } catch { return null; } };
const write = (name, code) => { try { localStorage.setItem(`omen-${name}`, code); } catch { /* It isn't kept then. */ } };
const own_names = { mine: 'Your program', before: 'The one before that', shared: 'From a link' };
const own = menu.querySelector('optgroup');
let shown, original, shared;
const list = () => {
  const names = Object.keys(own_names).filter(name => name === 'shared' ? shared !== undefined : read(name) !== null);
  own.replaceChildren(...names.map(name => new Option(own_names[name], name)));
  own.hidden = !names.length;
  menu.value = shown;
};

const open = (name, code) => {
  end('');
  turn++;
  clearTimeout(timer);
  [shown, original] = [name, code];
  area.value = code;
  area.setSelectionRange(0, 0);
  find('.edit').scrollTo(0, 0);
  draw();
  show('', false);
  list();
  says.textContent = 'Run it to see what it prints.';
};
const choose = async name => {
  if (name === 'shared') { open(name, shared); return; }
  if (name in own_names) { open(name, read(name)); return; }
  const file = await fetch(`programs/${name}.omen${version}`).catch(() => undefined);
  if (file?.ok) open(name, await file.text()); else says.textContent = "This example didn't load.";
};
menu.onchange = () => {
  if (location.hash) history.replaceState(null, '', location.pathname);
  choose(menu.value);
};

area.oninput = () => {
  turn++;
  // It is theirs from the first change.
  if (shown !== 'mine') {
    const last = read('mine');
    if (last !== null && last !== original) write('before', last);
    shown = 'mine';
    write('mine', area.value);
    if (location.hash) history.replaceState(null, '', location.pathname);
    list();
  }
  write('mine', area.value);
  draw();
  clearTimeout(timer);
  timer = setTimeout(check, 300);
};

// ---- Links ----

// The program is in the part of the address that browsers don't send to the server.
const through = async (bytes, stream) => new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());
const pack = async code => {
  const bytes = await through(new TextEncoder().encode(code), new CompressionStream('deflate-raw'));
  let text = '';
  for (const byte of bytes) text += String.fromCharCode(byte);
  return btoa(text).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
};
const unpack = async text => {
  const bytes = Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
  return new TextDecoder().decode(await through(bytes, new DecompressionStream('deflate-raw')));
};

share.onclick = async () => {
  // What it says about the code would replace what this says.
  clearTimeout(timer);
  if (!program) turn++;
  history.replaceState(null, '', '#code=' + await pack(area.value));
  const is_copied = await navigator.clipboard?.writeText(location.href).then(() => true, () => false);
  says.textContent = is_copied ? 'The link to this program is copied.' : 'The link to this program is in the address bar.';
};

const start = async () => {
  if (location.hash.startsWith('#code=')) {
    try {
      shared = await unpack(location.hash.slice('#code='.length));
      open('shared', shared);
      return;
    } catch {
      await choose('hello');
      says.textContent = "This link is broken, so here is an example instead.";
      return;
    }
  }
  await choose(read('mine') !== null ? 'mine' : 'hello');
};
addEventListener('hashchange', start);
start();
