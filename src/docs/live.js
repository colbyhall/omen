// Lets readers change the examples in a page and run them. omen.js does the work, in a
// worker, so code that never ends can be stopped. `keywords` is from the compiler.
{
const version = new URL(import.meta.url).searchParams.get('v');
const longest_load = 60000, longest_step = 5000;

// ---- The worker ----

let worker, count = 0;
const jobs = new Map();
const stop = problem => {
  worker?.terminate();
  worker = undefined;
  for (const job of jobs.values()) job.done({ problem });
};
const ask = question => new Promise(resolve => {
  if (!worker) {
    worker = new Worker(`worker.js?v=${version}`, { type: 'module' });
    worker.onmessage = ({ data }) => jobs.get(data.id)?.answer(data);
    worker.onerror = () => stop("The compiler didn't load.");
  }
  const id = ++count;
  let timer;
  const wait = (time, problem) => { clearTimeout(timer); timer = setTimeout(() => stop(problem), time); };
  const done = result => { clearTimeout(timer); jobs.delete(id); resolve(result); };
  jobs.set(id, { done, answer: data => data.stage ? wait(longest_step, 'This took too long, so it was stopped.') : done(data) });
  wait(longest_load, "The compiler didn't load.");
  worker.postMessage({ id, ...question });
});

// ---- Colors ----

const escape = text => text.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
// A comment, a text, something with an '@', a number and a word.
const parts = /(\/\/[^\n]*)|("(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])*'?)|(@"[^"\n]*"|@\w+)|\b(\d\w*(?:\.\d\w*)?)|\b([A-Za-z_]\w*)/g;
const is_type = word => /^([A-Z]\w*|[iuf]\d+|bool|void|usize|isize|type|anytype|noreturn)$/.test(word);
const color = code => {
  let html = '', at = 0;
  for (const found of code.matchAll(parts)) {
    const [whole, comment, text, special, number, word] = found;
    const name = comment ? 'c' : text ? 's' : special ? 'b' : number ? 'n' : keywords.includes(word) ? 'k' : is_type(word) ? 't' : '';
    html += escape(code.slice(at, found.index)) + (name ? `<span class="${name}">${escape(whole)}</span>` : escape(whole));
    at = found.index + whole.length;
  }
  return html + escape(code.slice(at));
};

// ---- An example ----

const make = (tag, properties) => Object.assign(document.createElement(tag), properties);

const enliven = (box, index) => {
  const pre = box.querySelector('pre'), before = pre.innerHTML, original = pre.textContent;
  const place = { path: box.dataset.path, start: +box.dataset.start, end: +box.dataset.end };
  const hint = 'Click the code to change it.';
  const says = make('span', { textContent: hint }), out = make('pre', { className: 'out', hidden: true, tabIndex: 0 });
  says.setAttribute('role', 'status');
  const edit = make('button', { type: 'button', className: 'plain', textContent: 'Edit' });
  const go = make('button', { type: 'button', textContent: 'Run' });
  const bar = make('div', { className: 'bar' }), buttons = make('div'), frame = make('div', { className: 'edit' }), inner = make('div');
  buttons.append(edit, go);
  bar.append(says, buttons);
  pre.replaceWith(frame);
  frame.append(inner);
  inner.append(pre);
  frame.after(bar, out);

  // Only while the code is being changed. It is on top of `pre`, which has the colors.
  let area, timer, turn = 0;
  const code = () => area ? area.value : original;
  const paint = (wrong = new Set()) => {
    if (!area && !wrong.size) { pre.innerHTML = before; return; }
    // The space keeps an empty last line as tall as the others.
    const text = code() + (code().endsWith('\n') || !code() ? ' ' : '');
    pre.innerHTML = color(text).split('\n').map((line, i) => wrong.has(i + 1) ? `<span class="bad">${line || ' '}</span>` : line).join('\n');
  };
  const show = (text, is_wrong) => {
    out.textContent = text.trimEnd();
    out.hidden = !out.textContent;
    out.classList.toggle('wrong', is_wrong);
  };

  // Lines are counted from the start of the example, and not of the file that it is in.
  const with_lines = text => {
    const wrong = new Set(), last = code().split('\n').length, start = place.path + ':';
    const shown = text.split('\n').map(line => {
      const numbers = line.startsWith(start) && line.slice(start.length).match(/^(\d+):\d+: /);
      const number = numbers && numbers[1] - box.dataset.line;
      if (!numbers || number < 1 || number > last) return line;
      wrong.add(number);
      return `line ${number}: ${line.slice(start.length + numbers[0].length)}`;
    });
    return [shown.join('\n'), wrong];
  };

  const answer = async runs => {
    const now = ++turn;
    clearTimeout(timer);
    if (runs) {
      says.textContent = 'Running…';
      paint();
      show('', false);
    }
    const result = await ask({ place, body: code(), runs });
    // It is about code that isn't there anymore.
    if (now !== turn) return;
    if (result.mistakes) {
      const [text, wrong] = with_lines(result.mistakes.map(mistake => mistake.text).join(''));
      paint(wrong);
      show(text, true);
      says.textContent = 'The compiler found a mistake.';
    } else if (result.problem) {
      paint();
      show(result.text ?? '', false);
      says.textContent = result.problem;
    } else if (result.is_right) {
      paint();
      show('', false);
      says.textContent = 'No mistakes.';
    } else {
      // What a test that went well ends with.
      const is_fine = result.code === 86, [text, wrong] = with_lines(result.text);
      paint(is_fine ? new Set() : wrong);
      show(text, !is_fine);
      const time = `${Math.max(1, Math.round(result.time))} ms`;
      const passed = /@expect/.test(code()) ? 'All checks passed' : 'It got to the end';
      says.textContent = is_fine ? `${passed}, in ${time}.` : 'It stopped.';
    }
  };

  const reset = () => {
    turn++;
    clearTimeout(timer);
    area?.remove();
    area = undefined;
    edit.textContent = 'Edit';
    says.textContent = hint;
    paint();
    show('', false);
  };
  const start = caret => {
    if (!area) {
      area = make('textarea', { id: `code-${index}`, value: original, spellcheck: false, autocapitalize: 'off', autocomplete: 'off', ariaLabel: 'Code of the example' });
      area.oninput = () => {
        turn++;
        paint();
        edit.textContent = 'Undo changes';
        clearTimeout(timer);
        timer = setTimeout(answer, 200, false);
      };
      area.onblur = event => { if (area?.value === original && !box.contains(event.relatedTarget)) reset(); };
      area.onkeydown = event => {
        if (event.key === 'Escape') { go.focus(); return; }
        if (event.key !== 'Enter' || event.isComposing) return;
        event.preventDefault();
        if (event.metaKey || event.ctrlKey) { answer(true); return; }
        const line = area.value.slice(0, area.selectionStart).split('\n').pop();
        // This way the browser can still undo it.
        document.execCommand('insertText', false, '\n' + line.match(/^ */)[0] + (line.trimEnd().endsWith('{') ? '    ' : ''));
      };
      pre.after(area);
      edit.textContent = 'Undo changes';
      paint();
    }
    area.focus({ preventScroll: true });
    area.setSelectionRange(caret, caret);
  };

  pre.onclick = event => {
    // Links still work, and so does copying some of it.
    if (event.target.closest('a') || !getSelection().isCollapsed) return;
    const at = document.caretPositionFromPoint?.(event.clientX, event.clientY);
    const range = at ? undefined : document.caretRangeFromPoint?.(event.clientX, event.clientY);
    const node = at?.offsetNode ?? range?.startContainer;
    let caret = original.length;
    if (node && pre.contains(node)) {
      const until = document.createRange();
      until.setStart(pre, 0);
      until.setEnd(node, at?.offset ?? range.startOffset);
      caret = until.toString().length;
    }
    start(caret);
  };
  edit.onclick = () => { if (area) reset(); else start(0); };
  go.onclick = () => {
    if (location.protocol === 'file:') {
      says.textContent = "Browsers don't run this from a file. Open the page through a web server.";
      return;
    }
    answer(true);
  };
};

document.querySelectorAll('.example[data-path]').forEach(enliven);
}
