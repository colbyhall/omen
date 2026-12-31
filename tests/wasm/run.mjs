// Compiles a program for the web and runs it, with Node in the place of a page:
//
//   node tests/wasm/run.mjs program.omen
//   node tests/wasm/run.mjs std --tests     every test in it, each by itself

import { spawnSync } from 'node:child_process';
import { readFileSync, writeSync } from 'node:fs';

const compiler = 'omen-out/omen';

class Exit { constructor(code) { this.code = code; } }

// Returns the exit code.
const run = (module, print, test) => {
    let memory;
    const env = {
        write: (stream, bytes, count) => print(stream, new Uint8Array(memory.buffer, bytes, count)),
        exit: (code) => { throw new Exit(code); },
        chosen_test: () => test,
    };
    const instance = new WebAssembly.Instance(module, { env });
    memory = instance.exports.memory;
    try {
        instance.exports.main();
        return 0;
    } catch (problem) {
        if (problem instanceof Exit) return problem.code;
        const text = `${problem.stack}\n`;
        print(2, new TextEncoder().encode(text));
        return 70;
    }
};

const [path, mode] = process.argv.slice(2);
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
