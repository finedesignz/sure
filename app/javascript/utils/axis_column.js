// The width an axis column needs for its amounts: a currency and locale set how
// wide they are ("$1.5K" is short, "CHF 150K" is not). `base` is the column's
// usual width and `padding` the gap between an amount and the plot.
export default function axisColumnWidth(
  svg,
  labels,
  { base, padding, styles = {} },
) {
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

  // Amounts that fit keep the usual column. A wider one gets room to spare: a
  // glyph can paint a little past its measured advance.
  return widest + padding <= base ? base : Math.ceil(widest) + padding + 2;
}
