// The search. `search.js` has what can be found: the name, what it is, and its page. That
// is from the folder in `data-from`, if the search has one.
{
const box = document.querySelector('.find input'), list = document.querySelector('.find ul');
let on = 0;
// The names that end with it come first, then those where something starts with it.
const rank = (name, q) => {
  const last = name.slice(name.lastIndexOf('.') + 1);
  return last == q ? 0 : last.startsWith(q) ? 1 : last.includes(q) ? 2 : 3;
};
const search = () => {
  const q = box.value.trim().toLowerCase();
  const found = q ? INDEX.map(e => [...e, e[0].toLowerCase()]).filter(e => e[3].includes(q))
    .sort((a, b) => rank(a[3], q) - rank(b[3], q) || a[3].length - b[3].length).slice(0, 8) : [];
  on = Math.min(on, Math.max(0, found.length - 1));
  list.replaceChildren(...found.map(([name, kind, page], i) => {
    const item = document.createElement('li'), link = document.createElement('a'), small = document.createElement('small');
    if (i == on) item.className = 'on';
    link.href = (box.dataset.from ?? '') + page;
    small.textContent = kind;
    link.append(name, small);
    item.append(link);
    return item;
  }));
  if (!found.length) {
    const none = document.createElement('li');
    none.className = 'no';
    none.textContent = 'Nothing found';
    list.append(none);
  }
  list.hidden = !q;
};
box.oninput = () => { on = 0; search(); };
box.onkeydown = e => {
  if (e.key == 'ArrowDown' || e.key == 'ArrowUp') { e.preventDefault(); on = Math.max(0, on + (e.key == 'ArrowDown' ? 1 : -1)); search(); }
  else if (e.key == 'Enter') { list.querySelectorAll('a')[on]?.click(); }
  else if (e.key == 'Escape') { box.value = ''; search(); }
};
document.addEventListener('click', e => { if (!e.target.closest('.find') || e.target.closest('.find a')) list.hidden = true; });
document.addEventListener('keydown', e => {
  if (e.key == '/' && !e.target.closest('input') && !e.metaKey && !e.ctrlKey && !e.altKey) { e.preventDefault(); box.focus(); }
});
}
