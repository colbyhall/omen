// The page of words.omen.

import { count_words } from './words.js';

export const functions = {};
export const after = (omen) => {
    for (const [text, count] of [['one crow, two owls', 4], ['', 0], ['été à la mer', 4]]) {
        if (count_words(omen, text) !== count) throw new Error(`'${text}' has ${count} words`);
    }
};
