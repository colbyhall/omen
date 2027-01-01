// A page for ball.omen without a picture, for the tests.

let drawn = [];
export const functions = {
    clear: () => { drawn = []; },
    draw_circle: (x, y, radius) => { drawn.push([x, y, radius].map(Math.round).join()); },
};

const check = (circle) => { if (drawn.join(' ') !== circle) throw new Error(`there is ${drawn.join(' ')} and not ${circle}`); };

export const after = ({ on_frame, on_click }) => {
    on_frame(1);
    check('130,110,12');
    on_click(285, 20);
    on_frame(0.1);
    check('288,27,12');
    on_frame(0.1);
    check('279,34,12');
};
