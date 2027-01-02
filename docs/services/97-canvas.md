## 97 Drawing for Pages: `userspace/lib/web/canvas`

- **97.1 Purpose:** What `<canvas>` needs and `lib:draw` does not do: ground that can be seen through, and the [22 ways to mix colors](https://www.w3.org/TR/compositing-1/) that only look at one color part at a time. It knows nothing about scripts; those are in `lib:web/dom` (87.35).
- **97.2 How it draws:** `lib:draw` says how much of each pixel a shape covers (18.6), and this mixes the color into it. Pixels are `0xAARRGGBB`, and the color is not multiplied by the alpha, as scripts read and write it so. *(Trade-off: a color that is written into an almost clear pixel and read again can differ a little.)* Ways that also change what is beside the shape, such as `copy`, clear the rest of the clip.
- **97.3 Pictures:** Between pixels when they get larger, and the mean of up to 8x8 when they get smaller.
- **97.4 Text:** Letters are outlines in the fonts of the page, without hints, so they can be turned and scaled. `font_parse` reads the size, weight, slant and family of a CSS `font`.
- **97.5 Left out:** Hue, saturation, color and luminosity as ways to mix.
- **97.6 Color spaces: `space.odin`:** Canvases are in sRGB or Display P3, and video frames come with the primaries and curves of [WebCodecs](https://w3c.github.io/webcodecs/#videocolorspace). `Converter` goes from those to a canvas by way of linear light, with tables in place of powers. Colors outside of the canvas are cut off. *(Trade-off: so is all of HDR that is brighter than its reference white, as nothing maps it into the range of the screen.)*
