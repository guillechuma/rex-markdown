-- Checks the Markdown parser and layout. run.sh runs it with "rex do".
package.path = rex.args.repo .. "/?.lua;" .. package.path
local render = require("render")

local failures, count = {}, 0
local function page(text, width)
  return render.layout(render.parse(text), width or 40, function(dest) return dest end)
end
local function plain(lines)
  local out = {}
  for i, line in ipairs(lines) do
    local pieces = {}
    for _, piece in ipairs(line) do pieces[#pieces + 1] = piece.text end
    out[i] = table.concat(pieces):gsub("%s+$", "")
  end
  return table.concat(out, "\n")
end
local function expect(name, got, want)
  count = count + 1
  if got ~= want then
    failures[#failures + 1] = ("%s\n  want: %q\n  got:  %q"):format(name, tostring(want), tostring(got))
  end
end
local function style_of(lines, text)
  for _, line in ipairs(lines) do
    for _, piece in ipairs(line) do if piece.text == text then return piece.style end end
  end
end

expect("paragraph lines join", plain(page("one\ntwo")), "one two")
expect("long text wraps at spaces", plain(page("aaaa bbbb cccc", 9)), "aaaa bbbb\ncccc")
expect("bullets nest", plain(page("- a\n  - b\n- c")), "• a\n  ◦ b\n• c")
expect("numbers continue", plain(page("3. a\n4. b")), "3. a\n4. b")
expect("tasks", plain(page("- [x] done\n- [ ] todo")), "✓ done\n☐ todo")
expect("table", plain(page("| a | bb |\n|---|---:|\n| ccc | d |")), "a   │ bb\n────┼───\nccc │  d")
expect("wide table stacks", plain(page("| Name | Long description | Owner | State |\n|---|---|---|---|\n| a | some words here | me | ok |\n| b | | you | no |", 24)),
  "Name      a\nLong      some words\ndescript  here\nion\nOwner     me\nState     ok\n────────────────────────\nName      b\nOwner     you\nState     no")
expect("bold", style_of(page("x **y** z"), "y"), "+bold")
expect("italic", style_of(page("x *y* z"), "y"), "+italic")
expect("underscores inside words stay", plain(page("snake_case_name")), "snake_case_name")
expect("code span", style_of(page("x `y*z*` w"), "y*z*"), "code")
expect("escapes", plain(page("\\*not italic\\*")), "*not italic*")
expect("comments are hidden", plain(page("<!-- hidden -->\n\nshown")), "shown")
expect("settings at the top are hidden", plain(page("---\ntitle: x\n---\n\nshown")), "shown")
expect("empty file", #page(""), 0)
expect("windows line endings", plain(page("one\r\n\r\ntwo\r\n")), "one\n\ntwo")
expect("callout title", plain(page("> [!NOTE]\n> text")), "▎ Note\n▎ text")

local link = page("see [the docs](docs/a.md#b)")[1]
expect("link text", link[2].text, "the docs")
expect("link address", link[2].target.dest, "docs/a.md#b")
expect("reference link", page("[x][1]\n\n[1]: https://example.com")[1][1].target.dest, "https://example.com")
expect("bare address", page("go to https://example.com.")[1][2].target.dest, "https://example.com")

local anchors = {}
for _, line in ipairs(page("# One Two!\n\n## Same\n\n## Same")) do anchors[#anchors + 1] = line.anchor end
expect("section names match GitHub", table.concat(anchors, " "), "one-two same same-1")

-- Everything must fit the pane.
local sample = rex.fs.read(rex.args.sample)
for _, width in ipairs({ 100, 60, 36, 20 }) do
  local widest = 0
  for line in (plain(page(sample, width)) .. "\n"):gmatch("(.-)\n") do widest = math.max(widest, rex.text.width(line)) end
  expect("sample fits in " .. width, widest <= width, true)
end

return { checks = count, failures = failures }
