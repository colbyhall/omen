// Lets readers change the examples in a page and run them. omen.js does the work, in a
// worker, so code that never ends can be stopped.
const version = new URL(import.meta.url).search;
const { find_lines, make_area, paint } = await import('./editor.js' + version);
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
    worker = new Worker('worker.js' + version, { type: 'module' });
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

// ---- An example ----

const make = (tag, properties) => Object.assign(document.createElement(tag), properties);

const enliven = box => {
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
  const draw = wrong => {
    if (area || wrong?.size) paint(pre, code(), wrong); else pre.innerHTML = before;
  };
  const show = (text, is_wrong) => {
    out.textContent = text.trimEnd();
    out.hidden = !out.textContent;
    out.classList.toggle('wrong', is_wrong);
  };

  // Lines are counted from the start of the example, and not of the file that it is in.
  const with_lines = message => find_lines(message, code(), place.path, +box.dataset.line);

  const answer = async runs => {
    const now = ++turn;
    clearTimeout(timer);
    if (runs) {
      says.textContent = 'Running…';
      draw();
      show('', false);
    }
    const result = await ask({ place, body: code(), runs });
    // It is about code that isn't there anymore.
    if (now !== turn) return;
    if (result.mistakes) {
      const { text, wrong } = with_lines(result.mistakes.map(mistake => mistake.text).join(''));
      draw(wrong);
      show(text, true);
      says.textContent = 'The compiler found a mistake.';
    } else if (result.problem) {
      draw();
      show(result.text ?? '', false);
      says.textContent = result.problem;
    } else if (result.is_right) {
      draw();
      show('', false);
      says.textContent = 'No mistakes.';
    } else {
      // What a test that went well ends with.
      const is_fine = result.code === 86, { text, wrong } = with_lines(result.text);
      draw(is_fine ? undefined : wrong);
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
    draw();
    show('', false);
  };
  const start = caret => {
    if (!area) {
      area = make_area({ code: original, label: 'Code of the example', on_run: () => answer(true), on_escape: () => go.focus() });
      area.oninput = () => {
        turn++;
        draw();
        edit.textContent = 'Undo changes';
        clearTimeout(timer);
        timer = setTimeout(answer, 200, false);
      };
      area.onblur = event => { if (area?.value === original && !box.contains(event.relatedTarget)) reset(); };
      pre.after(area);
      edit.textContent = 'Undo changes';
      draw();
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
