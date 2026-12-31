// What the examples in the docs and the sandbox page need for editing code. The code is a
// `pre` with colors, and a `textarea` with the same text on top of it that is see-through.
// `keywords` is from the compiler.

const escape = text => text.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
// A comment, a text, something with an '@', a number and a word.
const parts = /(\/\/[^\n]*)|("(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])*'?)|(@"[^"\n]*"|@\w+)|\b(\d\w*(?:\.\d\w*)?)|\b([A-Za-z_]\w*)/g;
const is_type = word => /^([A-Z]\w*|[iuf]\d+|bool|void|usize|isize|type|anytype|noreturn)$/.test(word);
export const color = code => {
  let html = '', at = 0;
  for (const found of code.matchAll(parts)) {
    const [whole, comment, text, special, number, word] = found;
    const name = comment ? 'c' : text ? 's' : special ? 'b' : number ? 'n' : keywords.includes(word) ? 'k' : is_type(word) ? 't' : '';
    html += escape(code.slice(at, found.index)) + (name ? `<span class="${name}">${escape(whole)}</span>` : escape(whole));
    at = found.index + whole.length;
  }
  return html + escape(code.slice(at));
};

// Also marks these lines, counted from 1.
export const paint = (pre, code, wrong = new Set()) => {
  // The space keeps an empty last line as tall as the others.
  const text = code + (code.endsWith('\n') || !code ? ' ' : '');
  pre.innerHTML = color(text).split('\n').map((line, i) => wrong.has(i + 1) ? `<span class="bad">${line || ' '}</span>` : line).join('\n');
};

// Finds the lines that a message is about, which start with the path of the file. `before`
// is how many lines of that file aren't shown.
export const find_lines = (message, code, path, before = 0) => {
  const wrong = new Set(), last = code.split('\n').length, start = path + ':';
  const text = message.split('\n').map(line => {
    const numbers = line.startsWith(start) && line.slice(start.length).match(/^(\d+):\d+: /);
    const number = numbers && numbers[1] - before;
    if (!numbers || number < 1 || number > last) return line;
    wrong.add(number);
    return `line ${number}: ${line.slice(start.length + numbers[0].length)}`;
  });
  return { text: text.join('\n'), wrong };
};

// This way the browser can still undo it.
const insert = text => document.execCommand(text ? 'insertText' : 'delete', false, text);
const line_at = area => {
  const start = area.value.slice(0, area.selectionStart).lastIndexOf('\n') + 1;
  return { start, before: area.value.slice(start, area.selectionStart) };
};

// With `has_tabs`, Tab indents. After Escape it goes to the next thing on the page once, so
// that nobody is stuck in here.
export const make_area = ({ code, label, on_run, on_escape, has_tabs = false }) => {
  const area = Object.assign(document.createElement('textarea'), { value: code, spellcheck: false, autocapitalize: 'off', autocomplete: 'off', ariaLabel: label });
  let is_leaving = false;
  const indent = is_back => {
    const { selectionStart: from, selectionEnd: to, value } = area;
    if (from === to && !is_back) { insert(' '.repeat(4 - line_at(area).before.length % 4)); return; }
    // Whole lines, but not one where nothing is selected yet.
    const { start } = line_at(area), last = to > from && value[to - 1] === '\n' ? to - 1 : to;
    const end = value.indexOf('\n', last) < 0 ? value.length : value.indexOf('\n', last);
    const old = value.slice(start, end);
    const lines = old.split('\n').map(line => is_back ? line.replace(/^( {1,4}|\t)/, '') : line && '    ' + line);
    const changed = lines.join('\n');
    if (changed === old) return;
    area.setSelectionRange(start, end);
    insert(changed);
    if (from === to) {
      const caret = Math.max(start, from + changed.length - old.length);
      area.setSelectionRange(caret, caret);
    } else area.setSelectionRange(start, start + changed.length);
  };
  area.onkeydown = event => {
    const { key } = event, is_command = event.metaKey || event.ctrlKey, leaves = is_leaving;
    if (key !== 'Shift') is_leaving = key === 'Escape';
    if (event.isComposing || event.altKey) return;
    if (key === 'Escape') on_escape?.();
    else if (key === 'Enter' && is_command) {
      event.preventDefault();
      on_run();
    } else if (key === 'Tab' && has_tabs && !leaves && !is_command) {
      event.preventDefault();
      indent(event.shiftKey);
    }
  };
  // The keyboards of phones don't say which key it is, but they do say what it adds.
  area.onbeforeinput = event => {
    const { before } = line_at(area);
    if (event.isComposing) return;
    if (event.inputType === 'insertLineBreak') {
      event.preventDefault();
      insert('\n' + before.match(/^ */)[0] + (before.trimEnd().endsWith('{') ? '    ' : ''));
    } else if (event.data === '}' && area.selectionStart === area.selectionEnd && /^( {4})+$/.test(before)) {
      // It ends a block, so it goes as far left as where that starts.
      event.preventDefault();
      area.setSelectionRange(area.selectionStart - 4, area.selectionStart);
      insert('}');
    }
  };
  return area;
};

// A program as the last part of a link, which browsers don't send to the server.
const through = async (bytes, stream) => new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());
export const pack = async code => {
  const bytes = await through(new TextEncoder().encode(code), new CompressionStream('deflate-raw'));
  let text = '';
  for (const byte of bytes) text += String.fromCharCode(byte);
  return btoa(text).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
};
export const unpack = async text => {
  const bytes = Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
  return new TextDecoder().decode(await through(bytes, new DecompressionStream('deflate-raw')));
};
