// Pandoc loads this header before its title, authors and document body.
#let print-mode = sys.inputs.at("style", default: "everforest") == "print"
#let ink = if print-mode { black } else { rgb("#293b3c") }
#let accent = if print-mode { black } else { rgb("#24665a") }
#let blue = if print-mode { black } else { rgb("#246180") }
#let rule = if print-mode { luma(75%) } else { rgb("#c6d5d0") }
#let tint = if print-mode { white } else { rgb("#f2f6f3") }
#let mono = ("Maple Mono NF", "Menlo", "DejaVu Sans Mono")

#set page(
  footer: context [
    #line(length: 100%, stroke: 0.5pt + rule)
    #set text(font: "Helvetica Neue", size: 8.5pt, fill: ink)
    #h(1fr) #counter(page).display("1 / 1", both: true)
  ],
)
#set text(fill: ink, hyphenate: false)
#let markdown-body(doc) = {
  // Pandoc sets justification in its document wrapper. Override it inside.
  set par(justify: false, leading: 0.66em, spacing: 1.05em)
  doc
}
#set enum(spacing: 0.55em, numbering: n => text(fill: accent, weight: "semibold")[#n.])
#set list(spacing: 0.4em)
#show regex("[☐☒]"): set text(font: "DejaVu Sans Mono", size: 1.15em, fill: accent)
#show list: it => {
  // GFM task items already have their own marker.
  let task(item) = {
    let body = item.body
    let start = if body.has("children") { body.children.first() } else { body }
    start.has("text") and start.text.starts-with(regex("^[☐☒]"))
  }
  if it.children.all(task) {
    for item in it.children {
      block(inset: (left: 1em), spacing: 0.45em, item.body)
    }
  } else { it }
}
#show heading: set text(font: "Avenir Next", weight: "bold", fill: ink)
#show heading: set block(above: 1.45em, below: 0.6em)
#show heading.where(level: 1): set text(size: 23pt)
#show heading.where(level: 2): set text(size: 16pt, fill: accent)
#show heading.where(level: 3): set text(size: 13pt, fill: blue)
#show link: set text(fill: blue)
#show link: underline.with(stroke: 0.5pt + blue, offset: 2pt)
#show quote.where(block: true): it => block(
  width: 100%, inset: 9pt, stroke: (left: 2pt + accent), fill: tint, it.body,
)

#show raw: set text(font: mono, size: 9pt, ligatures: false)
#show raw: set raw(theme: none) if print-mode
#show raw.where(block: false): it => {
  set text(fill: blue, weight: "medium")
  if it.text.len() > 32 { it } else {
    box(it, fill: tint, stroke: 0.4pt + rule, radius: 3pt, inset: (x: 3pt, y: 1.5pt))
  }
}
#show raw.where(block: true): it => block(
  width: 100%, fill: tint, stroke: 0.5pt + rule, radius: 4pt,
  inset: (x: 11pt, y: 9pt), breakable: true,
  {
    set par(leading: 0.5em, spacing: 0pt)
    if it.lang != none {
      block(sticky: true, below: 5pt,
        text(font: "Avenir Next", size: 8pt, fill: accent, weight: "bold",
             tracking: 0.08em, upper(it.lang)))
    }
    it
  },
)
#show math.equation.where(block: true): set text(size: 13pt)

#show figure.where(kind: table): set block(breakable: true)
#show table: set text(size: 9.5pt)
#show table: set par(leading: 0.48em)
#set table(
  inset: (x: 8pt, y: 6pt),
  stroke: (y: 0.4pt + rule),
  fill: (_, y) => if y == 0 { if print-mode { luma(94%) } else { rgb("#deedf0") } }
                  else if calc.even(y) { tint },
)
#show table.cell.where(y: 0): set text(fill: blue, weight: "bold")
