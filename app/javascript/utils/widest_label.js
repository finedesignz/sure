// The width of the longest of some labels as an svg would draw them, for
// sizing an axis column: a currency and locale set how wide an amount is
// ("$1.5K" is short, "CHF 150K" is not).
export default function widestLabel(svg, labels, styles = {}) {
  const probe = svg.append("g");
  const texts = probe
    .selectAll("text")
    .data(labels)
    .join("text")
    .text((label) => label);
  for (const [name, value] of Object.entries(styles)) texts.style(name, value);

  const widest = Math.max(
    0,
    ...texts.nodes().map((node) => node.getComputedTextLength()),
  );
  probe.remove();

  // Rounded up with room to spare: a glyph can paint a little past its
  // measured advance.
  return Math.ceil(widest) + 2;
}
