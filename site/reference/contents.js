// Shows in the contents of the reference where the reader is.
const links = new Map([...document.querySelectorAll('nav.side a[href^="#"]')].map(link => [link.hash.slice(1), link]));
const headings = [...links.keys()].map(id => document.getElementById(id));
const menu = document.querySelector('.menu');
let here;
const update = () => {
  const next = headings.findIndex(heading => heading.getBoundingClientRect().top > 130);
  const link = links.get(headings.at(next < 0 ? -1 : Math.max(next - 1, 0)).id);
  if (link === here) return;
  here?.removeAttribute('aria-current');
  link.setAttribute('aria-current', 'location');
  here = link;
  // Only moves the contents, and not the page.
  const side = link.closest('.side'), area = side.getBoundingClientRect(), { top, bottom } = link.getBoundingClientRect();
  if (top < area.top + 30 || bottom > area.bottom - 30) side.scrollTop += top - area.top - area.height / 3;
};
addEventListener('scroll', () => requestAnimationFrame(update), { passive: true });
update();
// On a phone, they are on top of the text.
menu.addEventListener('click', event => { if (event.target.closest('a')) menu.open = false; });
