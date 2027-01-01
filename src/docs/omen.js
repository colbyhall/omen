// The Omen compiler in a page, or in Node. It is src/web.omen as a .wasm file.
//
//   const compiler = await load_compiler(fetch('compiler.wasm'));
//   const { program, mistakes } = await compiler.compile({ 'main.omen': source });
//   if (program) await run(program, { print: text => console.log(text) });

const encoder = new TextEncoder();

// What a program for the web needs from its page. `memory` returns its memory.
const functions_for = (memory, print) => {
  const decoders = [new TextDecoder(), new TextDecoder()];
  return {
    write: (stream, at, count) => {
      const bytes = new Uint8Array(memory().buffer, at, count);
      print(decoders[stream === 2 ? 1 : 0].decode(bytes, { stream: true }), stream === 2 ? 'stderr' : 'stdout');
    },
    exit: code => { throw new Exit(code); },
    chosen_test: () => 0,
  };
};
class Exit { constructor(code) { this.code = code; } }

class NoMemory extends Error {}

// `source` is what `fetch` returns, or the bytes.
export const load_compiler = async source => {
  const given = await source;
  const module = await (given instanceof Uint8Array ? WebAssembly.compile(given) : given.arrayBuffer().then(WebAssembly.compile));
  // None after it stopped because of a bug, since nobody knows what is in its memory then.
  let omen = null;

  // `ask` gets the compiler and a function that puts text in its memory.
  const answer = async (files, ask) => {
    let said = '';
    if (!omen) {
      let fresh;
      ({ exports: fresh } = await WebAssembly.instantiate(module, { env: functions_for(() => fresh.memory, text => { said += text; }) }));
      omen = fresh;
      omen.main();
    }
    const put = text => {
      const bytes = encoder.encode(text), at = omen.room(bytes.length);
      if (!at && bytes.length) throw new NoMemory();
      new Uint8Array(omen.memory.buffer, at, bytes.length).set(bytes);
      return [at, bytes.length];
    };
    try {
      omen.clear();
      for (const [path, text] of Object.entries(files)) if (!omen.add_file(...put(path), ...put(text))) throw new NoMemory();
      const outcome = ask(omen, put);
      const result = new Uint8Array(omen.memory.buffer, omen.result_at(), omen.result_len()).slice();
      if (outcome === 0) return { program: result };
      if (outcome === 1) return { mistakes: JSON.parse(new TextDecoder().decode(result)) };
      if (outcome === 2) return { is_missing: true };
      throw new NoMemory();
    } catch (problem) {
      omen = null;
      const why = problem instanceof Exit ? said
        : problem instanceof NoMemory ? 'there is no memory left'
        : problem instanceof RangeError ? 'the code is nested too deeply' : `${problem}`;
      throw new Error(`The compiler stopped: ${why}`);
    }
  };

  return {
    // The first file is the one with `main`.
    compile: files => answer(files, (omen, put) => omen.compile(...put(Object.keys(files)[0]))),
    // The test in the file `path`, from its `{` at `start` to its `}` before `end`, but with
    // `body` in between.
    compile_example: (files, { path, start, end }, body) =>
      answer(files, (omen, put) => omen.compile_example(...put(path), start, end, ...put(body))),
  };
};

// The exit code, which is 0 if the program got to its end.
export const run = async (program, { print, functions = {} }) => {
  let memory;
  const { instance } = await WebAssembly.instantiate(program, { env: { ...functions_for(() => memory, print), ...functions } });
  memory = instance.exports.memory;
  try {
    instance.exports.main();
    return 0;
  } catch (problem) {
    if (problem instanceof Exit) return problem.code;
    const is_stack = problem instanceof RangeError || /unreachable/i.test(problem.message);
    print(is_stack ? 'There is no more room on the stack.\n' : `${problem}\n`, 'stderr');
    return 1;
  }
};
