export const count_words = (omen, text) => {
  const bytes = new TextEncoder().encode(text);
  const start = omen.alloc(bytes.length);
  if (start === 0 && bytes.length > 0) throw new Error('there is no memory left');
  new Uint8Array(omen.memory.buffer, start, bytes.length).set(bytes);
  const count = omen.count_words(start, bytes.length);
  omen.free(start, bytes.length);
  return count;
};
