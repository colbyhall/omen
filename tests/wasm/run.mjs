// Compiles a program for the web and runs it, with Node in the place of a page:
//
//   node tests/wasm/run.mjs program.omen
//   node tests/wasm/run.mjs std --tests     every test in it, each by itself
//
// If there is a program.mjs next to it, that is the page. Its `functions` are for the
// program to call, and `after` gets what the program exports, once `main` is done.

import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, writeSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const compiler = 'omen-out/omen';

class Exit { constructor(code) { this.code = code; } }

// Returns the exit code.
const run = (module, print, test) => {
    let memory;
    const env = {
        write: (stream, bytes, count) => print(stream, new Uint8Array(memory.buffer, bytes, count)),
        exit: (code) => { throw new Exit(code); },
        chosen_test: () => test,
        ...page.functions,
    };
    const instance = new WebAssembly.Instance(module, { env });
    memory = instance.exports.memory;
    try {
        instance.exports.main();
        page.after?.(instance.exports);
        return 0;
    } catch (problem) {
        if (problem instanceof Exit) return problem.code;
        const text = `${problem.stack}\n`;
        print(2, new TextEncoder().encode(text));
        return 70;
    }
};

const [path, mode] = process.argv.slice(2);
const page_path = path.replace(/\.omen$/, '.mjs');
const page = page_path !== path && existsSync(page_path) ? await import(pathToFileURL(page_path)) : {};
const options = ['build', '--target', 'wasm32-web'].concat(mode === '--tests' ? ['--tests'] : []);
const built = spawnSync(compiler, [...options, path], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] });
if (built.status !== 0) process.exit(2);
const module = new WebAssembly.Module(readFileSync(built.stdout.trim()));
if (mode === '--tests') {
    const passed = 86;
    // Each test ends with an exit code, so this means that there is none with this number.
    const none = 0;
    let count = 0;
    let failed = 0;
    for (;; count++) {
        let text = '';
        const code = run(module, (_, bytes) => { text += new TextDecoder().decode(bytes); }, count);
        if (code === none) break;
        if (code === passed) continue;
        failed++;
        console.log(`test ${count} ended with ${code}\n${text}`);
    }
    console.log(failed ? `${count - failed} passed, ${failed} failed` : `${count} passed`);
    process.exit(failed ? 1 : 0);
}
process.exit(run(module, (stream, bytes) => {
    for (let done = 0; done < bytes.length;) done += writeSync(stream, bytes, done);
}, 0));
