// Runs the examples in the pages of `omen docs file.omen --live compiler.wasm`, the way
// that a page does it:
//
//   node tests/wasm/examples.mjs [--save] site tests/docs/live.omen
//
// `site` is the whole website: std, the guide, the reference and the programs in the
// sandbox. It makes the compiler for the web first. It prints how many ran for each, and
// what is wrong with the ones that didn't pass. `--save` puts what the examples in the
// guide and the reference print into their files.

import { spawnSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { load_compiler, run } from '../../src/docs/omen.js';

const omen = (...options) => {
    const { status, stdout, stderr } = spawnSync('omen-out/omen', options, { encoding: 'utf8' });
    if (status !== 0) { console.error(stdout + stderr); process.exit(2); }
    return stdout.trim();
};
const paths = process.argv.slice(2).filter((option) => option !== '--save');
const saves = process.argv.includes('--save');
omen('run', 'site/build.omen');
const site = 'omen-out/site';
const wasm = `${site}/std/compiler.wasm`;
const compiler = await load_compiler(readFileSync(wasm));

const plain = (html) => html.replace(/<[^>]*>/g, '').replace(/&(lt|gt|quot|amp);/g, (_, name) => ({ lt: '<', gt: '>', quot: '"', amp: '&' })[name]);
let failed = 0;
const check = (is_right, name, what) => {
    if (is_right) return;
    failed++;
    console.log(`${name}: ${what}`);
};

// What a program prints, and its exit code.
const result_of = async (program) => {
    let text = '';
    const code = await run(program, { print: (more) => { text += more; } });
    return { code, text };
};
// Every page is the `index.html` of a folder.
const pages_in = (folder) => readdirSync(folder, { recursive: true }).filter((name) => name.endsWith('.html')).sort();
const messages = (mistakes) => mistakes.map((mistake) => mistake.text).join('');

for (const path of paths) {
    const folder = path === 'site' ? `${site}/std` : omen('docs', path, '--live', wasm).replace(/\/index\.html$/, '');
    const sources = JSON.parse(readFileSync(`${folder}/sources.json`, 'utf8'));
    let count = 0;
    let others = 0;
    // There can be others from an older version.
    for (const page of pages_in(folder).filter((name) => /(^|\/)index\.html$/.test(name))) {
        const html = readFileSync(`${folder}/${page}`, 'utf8');
        for (const [, data, code] of html.matchAll(/<div class="example"([^>]*)><span>Example<\/span><pre class="look">(.*?)<\/pre>/gs)) {
            if (!data) { others++; continue; }
            count++;
            const get = (name) => plain(data.match(new RegExp(`data-${name}="([^"]*)"`))[1]);
            const place = { path: get('path'), start: +get('start'), end: +get('end') };
            const name = `${page} at line ${get('line')}`;
            const body = plain(code);

            const { program, mistakes } = await compiler.compile_example(sources, place, body);
            if (!program) { check(false, name, mistakes ? messages(mistakes) : 'it is missing'); continue; }
            const { code: exit_code, text } = await result_of(program);
            check(exit_code === 86 && text === '', name, `it ended with ${exit_code}\n${text}`);

            // The first line of the body is the one after the `{`.
            const wrong = await compiler.compile_example(sources, place, `no_such_name;\n${body}`);
            const [first] = wrong.mistakes ?? [{}];
            check(first.path === place.path && first.line === +get('line') + 1 && first.column === 1, name, 'a mistake is in the wrong place');
        }
    }
    check(count > 0, path, 'it has no examples that run');
    console.log(`${path}: ${count} ran, and ${others} can't`);
}

// The guide, the reference and the front page. Each example has what it prints right after it, which is
// also what the page shows before anyone runs it.
const editor = readFileSync(`${site}/std/editor.js`, 'utf8');
const { find_lines, pack, unpack } = await import('data:text/javascript,' + encodeURIComponent(editor));
const pages = [['site/front.md', 'index.html']];
const files_in = (folder) => readdirSync(folder).filter((name) => name.endsWith('.md'));
for (const name of files_in('site/guide')) pages.push([`site/guide/${name}`, `guide/${name.replace('.md', '')}/index.html`]);
// All of these are in one page.
for (const name of files_in('site/reference')) pages.push([`site/reference/${name}`, 'reference/index.html', name.replace('.md', '')]);
for (const [path, page, topic] of pages) {
    const text = readFileSync(path, 'utf8');
    let saved = '';
    let at = 0;
    const examples = [];
    for (const found of text.matchAll(/^```omen( broken)?\n(.*?)\n```\n(\n```output\n(.*?)```$)?/gms)) {
        const [whole, broken, code, has_output, output] = found;
        const name = `${path} at line ${text.slice(0, found.index).split('\n').length}`;
        const { program, mistakes } = await compiler.compile({ 'main.omen': code });
        const result = program ? await result_of(program) : { code: 1, text: messages(mistakes) };
        const prints = (broken ? find_lines(result.text, code, 'main.omen').text : result.text).trimEnd();
        const is_right = (result.code === 0) === !broken;
        check(is_right, name, `it ended with ${result.code}\n${prints}`);
        check(has_output, name, "it doesn't say what it prints");
        if (!saves) check(output?.trimEnd() === prints, name, `it prints something else:\n${prints}`);
        const start = found.index + whole.lastIndexOf('```output\n');
        if (has_output && is_right) saved += text.slice(at, start) + '```output\n' + prints + '\n```';
        if (has_output && is_right) at = found.index + whole.length;
        examples.push({ name, code, prints });
    }
    if (saves) { writeFileSync(path, saved + text.slice(at)); continue; }
    const whole_page = readFileSync(`${site}/${page}`, 'utf8');
    const [, html] = topic ? whole_page.match(new RegExp(`(<h2 id="${topic}">.*?)(<h2 id=|</main>)`, 's')) ?? [, ''] : [, whole_page];
    const boxes = [...html.matchAll(/<div class="example" data-program[^>]*><pre class="look">(.*?)<\/pre><pre class="out[^>]*>(.*?)<\/pre>/gs)];
    // The examples with C in them can't run on a page.
    check((examples.length > 0 || path.endsWith('/calling-c.md')) && boxes.length === examples.length, page, `it has ${boxes.length} of ${examples.length} examples`);
    for (const [i, { name, code, prints }] of examples.entries()) {
        check(plain(boxes[i]?.[1] ?? '') === code && plain(boxes[i]?.[2] ?? '') === prints, name, 'the page shows something else');
        check(await unpack(await pack(code)) === code, name, 'its link to the sandbox is wrong');
    }
    // A name between the braces is from site/page.html.
    check(!/\{\{\w+\}\}/.test(whole_page), page, 'something is missing in it');
    const ids = [...whole_page.matchAll(/ id="([^"]+)"/g)].map(([, id]) => id);
    for (const [i, id] of ids.entries()) check(ids.indexOf(id) === i, page, `two things in it are at '#${id}'`);
    console.log(`${path}: ${examples.length} ran`);
}

// Links to other pages of the website and to headings, also those that the search finds. No
// address has the name of a page's file in it.
const contents = new Map(pages_in(site).map((page) => [page, readFileSync(`${site}/${page}`, 'utf8')]));
const check_link = (page, address) => {
    if (/^(https?|mailto):/.test(address)) return;
    const { pathname, hash } = new URL(address, `http://site/${page.replace(/index\.html$/, '')}`);
    const file = `${pathname.slice(1)}${pathname.endsWith('/') ? 'index.html' : ''}`;
    const is_there = hash ? contents.get(file)?.includes(`id="${decodeURIComponent(hash.slice(1))}"`) : contents.has(file) || existsSync(`${site}/${file}`) && !statSync(`${site}/${file}`).isDirectory();
    check(is_there, page, `its link to '${address}' leads nowhere`);
    check(!pathname.endsWith('.html'), page, `its link to '${address}' names a file`);
};
for (const [page, html] of contents) {
    check(/(^|\/)index\.html$/.test(page), page, 'it has to be in a folder of its own');
    for (const [, address] of html.matchAll(/ (?:href|src)="([^"]+)"/g)) check_link(page, address);
}
for (const [, address] of readFileSync(`${site}/std/search.js`, 'utf8').matchAll(/,"([^"]*)"\],$/gm)) check_link('std/index.html', address);

// The sandbox. Every program in its menu has to be there, and its files have to be parsed.
const play = readFileSync(`${site}/play/index.html`, 'utf8');
const programs = [...play.matchAll(/<option value="(\w+)">/g)].map(([, name]) => name);
check(programs.length > 0 && !play.includes('{{'), 'the sandbox', 'its page is wrong');
for (const name of programs) {
    const source = readFileSync(`${site}/play/programs/${name}.omen`, 'utf8');
    const { program, mistakes } = await compiler.compile({ 'main.omen': source });
    if (!program) { check(false, name, messages(mistakes)); continue; }
    const { code, text } = await result_of(program);
    check(code === 0 && text, name, `it ended with ${code}\n${text}`);
}
for (const path of ['play/play.js', 'play/worker.js', 'std/live.js', 'std/worker.js', 'std/editor.js']) {
    const { status, stderr } = spawnSync('node', ['--check', '--input-type=module'], { input: readFileSync(`${site}/${path}`), encoding: 'utf8' });
    check(status === 0, path, stderr);
}

// A whole program, in several files.
const files = {
    'main.omen': 'const std = @import("std");\nconst other = @import("more/other.omen");\nconst main = fn() void { std.io.print("{d}\\n", .{other.three}); };\n',
    'more/other.omen': 'pub const three = 3;\n',
};
const whole = await compiler.compile(files);
check((await result_of(whole.program)).text === '3\n', 'a program', 'it prints something else');
const { mistakes } = await compiler.compile({ 'main.omen': 'const main = fn() void {\n    "é\\q";\n};\n' });
check(messages(mistakes).startsWith('main.omen:2:'), 'a mistake', messages(mistakes));
check((await compiler.compile({ 'main.omen': '@import("no.omen")' })).mistakes, 'a broken program', 'it compiles');
process.exit(failed ? 1 : 0);
