const plugin = require("tailwindcss/plugin")
const fs = require("fs")
const path = require("path")

module.exports = plugin(function({matchComponents, theme}) {
  let iconsDir = path.join(__dirname, "lucide/icons")
  let values = {}

  fs.readdirSync(iconsDir).forEach(file => {
    if (!file.endsWith(".svg")) return
    let name = path.basename(file, ".svg")
    values[name] = {name, fullPath: path.join(iconsDir, file)}
  })

  matchComponents({
    "lucide": ({name, fullPath}) => {
      // Paint strokes/fills black so CSS masks get opaque alpha (currentColor
      // inside a data-URI has no inherited color and can render invisible).
      let content = fs.readFileSync(fullPath).toString()
        .replace(/\r?\n|\r/g, "")
        .replace(/stroke="currentColor"/g, 'stroke="black"')
        .replace(/fill="currentColor"/g, 'fill="black"')
      content = encodeURIComponent(content)
      let size = theme("spacing.6")
      return {
        [`--lucide-${name}`]: `url('data:image/svg+xml;utf8,${content}')`,
        "-webkit-mask": `var(--lucide-${name})`,
        "mask": `var(--lucide-${name})`,
        "mask-repeat": "no-repeat",
        "mask-size": "100% 100%",
        "background-color": "currentColor",
        "vertical-align": "middle",
        "display": "inline-block",
        "width": size,
        "height": size
      }
    }
  }, {values})
})
