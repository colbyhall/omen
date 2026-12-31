// The page of calls.omen.

export const functions = { page_ready: (name, len) => len === 5 ? 300 : 0 };

const check = (is_right, what) => { if (!is_right) throw new Error(`${what} isn't right`); };

export const after = ({ memory, on_click, all_types, move, room, add_word }) => {
    on_click(3, -4);
    on_click(0, 2 ** 31 - 1);
    // What doesn't fit loses its upper bits, and any number but 0 is true.
    check(all_types(257, 65535, 2, -1n, 0.5) === 0, 'all_types');
    check(all_types(-1, 32767, 0, 0n, -Infinity) === 1, 'all_types');

    const at = room(24);
    const numbers = () => new Float32Array(memory.buffer, at, 6);
    numbers().set([1, 2, 10, 20]);
    // A struct is where it is in memory, and so is the place for a result.
    move(at + 16, at, at + 8);
    check(numbers().join() === '11,22,10,20,22,11', 'move');

    const words = ['one', 'two'].map((word) => {
        const bytes = new TextEncoder().encode(word);
        const place = room(bytes.length);
        new Uint8Array(memory.buffer).set(bytes, place);
        return [place, bytes.length];
    });
    add_word(...words[0]);
    check(add_word(...words[1]) === 2, 'add_word');
};
