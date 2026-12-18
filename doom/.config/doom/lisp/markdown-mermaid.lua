-- Keep rendered diagrams in Pandoc's media bag, off the source filesystem.
local function render(source)
  local env = pandoc.system.environment()
  local vars = PANDOC_WRITER_OPTIONS.variables
  local chrome = vars["mermaid-chrome"]
  if chrome then env.PUPPETEER_EXECUTABLE_PATH = tostring(chrome) end
  local args = {"-q", "-i", "-", "-o", "-", "-e", "png", "-s", "2"}
  if not source:match("^%s*%-%-%-") and not source:find("%%{", 1, true) then
    if vars["mermaid-header"] then
      source = tostring(vars["mermaid-header"]) .. source
    elseif vars["mermaid-print"] then
      table.insert(args, "-t")
      table.insert(args, "neutral")
    end
  end
  return pandoc.system.with_environment(env, function()
    return pandoc.pipe("mmdc", args, source)
  end)
end

function CodeBlock(block)
  if (block.classes[1] or ""):lower() ~= "mermaid" then return end
  local name = "mermaid-" .. pandoc.utils.sha1(block.text) .. ".png"
  local _, png = pandoc.mediabag.lookup(name)
  if not png then
    local ok, data = pcall(render, block.text)
    if not ok then
      pandoc.log.warn("Could not render Mermaid diagram. Keeping its source: " .. tostring(data))
      return
    end
    pandoc.mediabag.insert(name, "image/png", data)
    png = data
  end
  -- Convert the double-resolution image to points and fit it on a portrait page.
  local size = pandoc.image.size(png)
  local width = math.min(size.width * 72 / 192, 400, 540 * size.width / size.height)
  local image = pandoc.Image({}, name, "", {width = width .. "pt"})
  if FORMAT == "typst" then
    return pandoc.Para{pandoc.RawInline("typst", "#align(center)["), image,
                       pandoc.RawInline("typst", "]")}
  end
  return pandoc.Para{image}
end
