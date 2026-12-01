// Write many cells of an etui buffer at once.
//
// etui copies the whole cell array for every `set_cell` on JavaScript, so a
// picture drawn cell by cell is quadratic in the size of the screen. This
// copies the array once and writes every cell of the rectangle into it.
// It relies on the layout of etui 2's `Buffer` (`area` and `cells.data`).
import { Ok } from "../gleam.mjs";

export function draw(buffer, x0, y0, w, h, cell) {
  const area = buffer.area;
  const ax = area.position.x;
  const ay = area.position.y;
  const width = area.size.width;
  const height = area.size.height;
  const data = buffer.cells.data.slice();
  const top = Math.max(y0, ay);
  const bottom = Math.min(y0 + h, ay + height);
  const left = Math.max(x0, ax);
  const right = Math.min(x0 + w, ax + width);
  for (let y = top; y < bottom; y++) {
    for (let x = left; x < right; x++) {
      const index = (y - ay) * width + (x - ax);
      const result = cell(x - x0, y - y0, data[index]);
      if (result instanceof Ok) data[index] = result[0];
    }
  }
  const next = Object.create(Object.getPrototypeOf(buffer));
  Object.assign(next, buffer);
  next.cells = { ...buffer.cells, data };
  return next;
}

export const sin = Math.sin;
export const cos = Math.cos;
export const hypot = Math.hypot;
