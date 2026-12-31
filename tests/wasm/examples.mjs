// Runs the examples in the pages of `omen docs file.omen --live compiler.wasm`, the way
// that a page does it:
//
//   node tests/wasm/examples.mjs site tests/docs/live.omen
//
// `site` is the whole website, so that is about std and the programs in the sandbox. It
// makes the compiler for the web first. It prints how many ran for each, and what is wrong
// with the ones that didn't pass.

import { spawnSync } from 'node:child_process';
import { readdirSync, readFileSync } from 'node:fs';
import { load_compiler, run } from '../../src/docs/omen.js';

const omen = (...options) => {
    const { status, stdout, stderr } = spawnSync('omen-out/omen', options, { encoding: 'utf8' });
    if (status !== 0) { console.error(stdout + stderr); process.exit(2); }
    return stdout.trim();
};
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
const messages = (mistakes) => mistakes.map((mistake) => mistake.text).join('');

for (const path of process.argv.slice(2)) {
    const folder = path === 'site' ? `${site}/std` : omen('docs', path, '--live', wasm).replace(/\/index\.html$/, '');
    const sources = JSON.parse(readFileSync(`${folder}/sources.json`, 'utf8'));
    let count = 0;
    let others = 0;
    for (const page of readdirSync(folder).filter((name) => name.endsWith('.html')).sort()) {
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
