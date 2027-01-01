-- Turns Markdown text into lines of styled pieces, wrapped to a width.
--
-- render(text, width, resolve_link) returns a list of lines. Each line is a
-- list of pieces { text = , style = , link = , target = }, plus `src`, the line
-- in the file it came from, and `anchor` when it starts a section. Pieces of the
-- same link share one `target` table, whose `dest` is the address as written.
--
-- For searching: `lead` is how many pieces at the start are not text (bullets,
-- a quote's bar), `pad` marks a piece that only fills space, and `join` is set
-- on a line that continues the one above, to what stood between them. Pieces of
-- the same table cell share one `cell`, and have a `join` of their own.

--
-- Big files take a while, and Rex stops a block that is busy for too long. So
-- both functions call `pause` often, if it is given, and it may yield.

local M = {}

local pause = function() end

local function width_of(s)
  if not s:find("[\128-\255]") then return #s end
  return rex.text.width(s)
end

-- ---------------------------------------------------------------- inline text

local ENTITIES = {
  amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", copy = "©",
  mdash = "—", ndash = "–", hellip = "…", rarr = "→", larr = "←", times = "×", middot = "·",
}

local function matching_bracket(s, i)
  -- s[i] is "["; returns the position of the "]" that closes it.
  local depth, j = 0, i
  while j <= #s do
    local c = s:sub(j, j)
    if c == "\\" then
      j = j + 1
    elseif c == "`" then
      local ticks = s:match("^`+", j)
      local close = s:find(ticks, j + #ticks, true)
      j = (close or j) + #ticks - 1
    elseif c == "[" then
      depth = depth + 1
    elseif c == "]" then
      depth = depth - 1
      if depth == 0 then return j end
    end
    j = j + 1
  end
end

local function link_target(s, i)
  -- s[i] is "("; returns the address and the position after ")".
  local dest, after = s:match("^%(%s*<([^>\n]*)>()", i)
  if not dest then
    local depth, j = 0, i + 1
    j = s:match("^%s*()", j)
    local start = j
    while j <= #s do
      local c = s:sub(j, j)
      if c == "\\" then j = j + 1
      elseif c == "(" then depth = depth + 1
      elseif c == ")" then
        if depth == 0 then break end
        depth = depth - 1
      elseif c:find("%s") then break end
      j = j + 1
    end
    dest, after = s:sub(start, j - 1), j
  end
  local close = s:match('^%s+"[^"]*"%s*%)()', after) or s:match("^%s+'[^']*'%s*%)()", after) or s:match("^%s*%)()", after)
  if close then return dest, close end
end

local function pair_emphasis(nodes)
  -- Matches opening and closing *, _ and ~ runs, and marks the nodes between.
  local openers = {}
  for i, node in ipairs(nodes) do
    if node.delim then
      if node.can_close then
        local k = #openers
        while k > 0 and #node.text > 0 do
          local open = nodes[openers[k]]
          local fits = open.delim == node.delim and #open.text > 0
          if fits and (open.can_close or node.can_open) and (open.size + node.size) % 3 == 0
            and not (open.size % 3 == 0 and node.size % 3 == 0) then
            fits = false
          end
          if fits and node.delim == "~" and #open.text ~= #node.text then fits = false end
          if fits then
            local n = (node.delim == "~") and #node.text or math.min(2, #open.text, #node.text)
            local mark = node.delim == "~" and "strike" or (n == 2 and "bold" or "italic")
            for m = openers[k] + 1, i - 1 do nodes[m][mark] = true end
            open.text, node.text = open.text:sub(n + 1), node.text:sub(n + 1)
            for m = #openers, k + 1, -1 do openers[m] = nil end
            if #open.text == 0 then
              openers[k] = nil
              k = k - 1
            end
          else
            k = k - 1
          end
        end
      end
      if node.can_open and #node.text > 0 then openers[#openers + 1] = i end
    end
  end
end

local function inline(s, refs)
  local nodes, plain = {}, {}
  local function flush()
    if #plain > 0 then
      nodes[#nodes + 1] = { text = table.concat(plain) }
      plain = {}
    end
  end
  local function add(node)
    flush()
    nodes[#nodes + 1] = node
  end
  local function add_link(label, dest)
    flush()
    local children = inline(label, refs)
    local target = { dest = dest }
    for _, child in ipairs(children) do
      child.link = child.link or target
      nodes[#nodes + 1] = child
    end
  end

  local i = 1
  while i <= #s do
    local c = s:sub(i, i)
    local next_i
    if c == "\\" then
      local escaped = s:match("^\\(%p)", i)
      if escaped then
        plain[#plain + 1] = escaped
        next_i = i + 2
      elseif s:sub(i + 1, i + 1) == "\n" then
        add({ br = true })
        next_i = i + 2
      end
    elseif c == "`" then
      local ticks = s:match("^`+", i)
      local from = i + #ticks
      local at = from
      while true do
        local a, b = s:find("`+", at)
        if not a then break end
        if b - a + 1 == #ticks then
          local code = s:sub(from, a - 1):gsub("\n", " ")
          if code:find("^ .* $") and code:find("%S") then code = code:sub(2, -2) end
          add({ text = code, code = true })
          next_i = b + 1
          break
        end
        at = b + 1
      end
      if not next_i then
        plain[#plain + 1] = ticks
        next_i = from
      end
    elseif c == "!" and s:sub(i + 1, i + 1) == "[" or c == "[" then
      local image = c == "!"
      local open = image and i + 1 or i
      local close = matching_bracket(s, open)
      if close then
        local label = s:sub(open + 1, close - 1)
        local dest, after
        if s:sub(close + 1, close + 1) == "(" then
          dest, after = link_target(s, close + 1)
        end
        if not dest then
          local ref = s:match("^%[([^%]]*)%]", close + 1)
          dest = refs[((ref and ref ~= "") and ref or label):lower()]
          after = close + 1 + (ref and #ref + 2 or 0)
        end
        if dest then
          if image then
            add_link("▣ " .. (label ~= "" and label or "image"), dest)
          else
            add_link(label, dest)
          end
          next_i = after
        end
      end
    elseif c == "<" then
      local url = s:match("^<(%a[%w+.-]+:[^%s<>]*)>", i)
      local mail = s:match("^<([%w._+-]+@[%w.-]+)>", i)
      local tag = s:match("^</?%a[^<>]*>", i)
      if url then
        add({ text = url, link = { dest = url } })
        next_i = i + #url + 2
      elseif mail then
        add({ text = mail, link = { dest = "mailto:" .. mail } })
        next_i = i + #mail + 2
      elseif s:find("^<!%-%-", i) then
        local _, e = s:find("-->", i, true)
        next_i = (e or #s) + 1
      elseif tag then
        if tag:lower():find("^<br") then add({ br = true }) end
        next_i = i + #tag
      end
    elseif c == "&" then
      local name = s:match("^&(%a+);", i)
      if name and ENTITIES[name] then
        plain[#plain + 1] = ENTITIES[name]
        next_i = i + #name + 2
      end
    elseif c == "h" and s:find("^https?://%S", i) and not s:sub(i - 1, i - 1):find("%w") then
      local url = s:match("^[^%s<>]+", i):gsub("[%.,;:!%?'\"%*_]+$", "")
      if url:sub(-1) == ")" and not url:find("(", 1, true) then url = url:sub(1, -2) end
      add({ text = url, link = { dest = url } })
      next_i = i + #url
    elseif c == "*" or c == "_" or c == "~" then
      local run = s:match("^%" .. c .. "+", i)
      if c == "~" and #run > 2 then
        plain[#plain + 1] = run
      else
        local before = i == 1 and " " or s:sub(i - 1, i - 1)
        local after = s:sub(i + #run, i + #run)
        if after == "" then after = " " end
        local left = not after:find("%s") and (not after:find("%p") or before:find("[%s%p]") ~= nil)
        local right = not before:find("%s") and (not before:find("%p") or after:find("[%s%p]") ~= nil)
        local can_open, can_close = left, right
        if c == "_" then
          can_open = left and (not right or before:find("%p") ~= nil)
          can_close = right and (not left or after:find("%p") ~= nil)
        end
        add({ text = run, delim = c, size = #run, can_open = can_open, can_close = can_close })
      end
      next_i = i + #run
    elseif c == "\n" then
      -- Two spaces at the end of a line force a break. Otherwise lines join.
      local last = plain[#plain]
      if s:sub(i - 2, i - 1) == "  " and last then
        add({ br = true })
      else
        plain[#plain + 1] = " "
      end
      next_i = i + 1
    end

    if not next_i then
      -- Take everything up to the next character that could mean something.
      local stop = s:find("[\\`!%[<&h%*_~\n]", i + 1) or #s + 1
      plain[#plain + 1] = s:sub(i, stop - 1)
      next_i = stop
    end
    i = next_i
  end
  flush()
  pair_emphasis(nodes)
  return nodes
end

-- --------------------------------------------------------------------- blocks

local function indent_of(s) return #s:match("^ *") end

local function list_marker(s)
  local lead, mark, rest = s:match("^( *)([-*+])(.*)$")
  local number
  if not mark then
    lead, number, mark, rest = s:match("^( *)(%d+)([.)])(.*)$")
    if number and #number > 9 then return nil end
  end
  if not mark or #lead > 3 or (rest ~= "" and not rest:find("^ ")) then return nil end
  local gap = #rest:match("^ *")
  if gap > 4 or gap == #rest then gap = 1 end
  local marker_width = #lead + (number and #number or 0) + 1
  return { mark = mark, number = tonumber(number), offset = marker_width + gap, text = rest:sub(gap + 1) }
end

local function is_rule(s)
  local compact = s:gsub(" ", "")
  return indent_of(s) < 4 and #compact >= 3 and (compact:find("^%-+$") or compact:find("^%*+$") or compact:find("^_+$")) ~= nil
end

local function fence_of(s)
  local lead, fence, info = s:match("^( *)(```+)([^`]*)$")
  if not fence then lead, fence, info = s:match("^( *)(~~~+)(.*)$") end
  if fence and #lead < 4 then return fence, info:match("^%s*(%S*)"), #lead end
end

local function heading_of(s)
  local marks, rest = s:match("^ ? ? ?(#+)(.*)$")
  if marks and #marks <= 6 and (rest == "" or rest:find("^ ")) then
    return #marks, (rest:gsub("%s+#+%s*$", ""):gsub("^%s*#*%s*$", ""):match("^%s*(.-)%s*$"))
  end
end

local function starts_block(s)
  return s:find("^ ? ? ?>") or heading_of(s) or fence_of(s) or is_rule(s)
end

local function split_row(s)
  s = s:match("^%s*|?(.-)%s*$")
  if s:sub(-1) == "|" and s:sub(-2, -2) ~= "\\" then s = s:sub(1, -2) end
  local cells, cell, i, in_code = {}, {}, 1, false
  while i <= #s do
    local c = s:sub(i, i)
    if c == "\\" and s:sub(i + 1, i + 1) == "|" then
      cell[#cell + 1] = "|"
      i = i + 1
    elseif c == "|" and not in_code then
      cells[#cells + 1] = table.concat(cell):match("^%s*(.-)%s*$")
      cell = {}
    else
      if c == "`" then in_code = not in_code end
      cell[#cell + 1] = c
    end
    i = i + 1
  end
  cells[#cells + 1] = table.concat(cell):match("^%s*(.-)%s*$")
  return cells
end

local function table_alignment(s)
  if not s:find("%-") or not s:find("|") or s:find("[^%s|:%-]") then return nil end
  local align = {}
  for i, cell in ipairs(split_row(s)) do
    if not cell:find("^:?%-+:?$") then return nil end
    local left, right = cell:sub(1, 1) == ":", cell:sub(-1) == ":"
    align[i] = left and right and "center" or right and "right" or "left"
  end
  return align
end

local parse

local function parse_list(lines, i, first)
  local list = { kind = "list", src = lines[i].src, items = {}, start = first.number, loose = false }
  local marker, blank_before = first, false
  while marker do
    local item = { { text = marker.text, src = lines[i].src } }
    local offset = marker.offset
    local fence = fence_of(marker.text)
    local last_blank = marker.text == ""
    i = i + 1
    marker = nil
    while i <= #lines do
      local text = lines[i].text
      if text:find("^%s*$") then
        item[#item + 1] = { text = "", src = lines[i].src }
        last_blank = true
      elseif indent_of(text) >= offset then
        local stripped = text:sub(offset + 1)
        if last_blank and #item > 1 and not fence then blank_before = true end
        local here = fence_of(stripped)
        if fence and here and here:sub(1, #fence) == fence then fence = nil elseif not fence then fence = here end
        item[#item + 1] = { text = stripped, src = lines[i].src }
        last_blank = false
      else
        local following = not is_rule(text) and list_marker(text)
        if following and following.mark == first.mark and (following.number ~= nil) == (first.number ~= nil) then
          marker = following
          if last_blank then list.loose = true end
          break
        end
        if last_blank or following or starts_block(text) then break end
        item[#item + 1] = { text = text:match("^%s*(.*)$"), src = lines[i].src }
      end
      i = i + 1
    end
    local task = item[1].text:match("^%[([ xX])%]%s")
    if task then item[1].text = item[1].text:sub(5) end
    list.items[#list.items + 1] = { blocks = parse(item), task = task and (task == " " and "todo" or "done"), src = item[1].src }
  end
  -- Blank lines inside one item only matter when it holds several paragraphs.
  if blank_before then
    for _, item in ipairs(list.items) do
      local paragraphs = 0
      for _, b in ipairs(item.blocks) do if b.kind == "paragraph" then paragraphs = paragraphs + 1 end end
      if paragraphs > 1 then list.loose = true end
    end
  end
  return list, i
end

parse = function(lines)
  local blocks, i = {}, 1
  while i <= #lines do
    pause()
    local text, src = lines[i].text, lines[i].src
    local level, title = heading_of(text)
    local fence, info, fence_indent = fence_of(text)
    local marker = not is_rule(text) and list_marker(text)
    if text:find("^%s*$") then
      i = i + 1
    elseif fence then
      local code = {}
      i = i + 1
      while i <= #lines do
        local close = lines[i].text:match("^ ? ? ?(" .. fence:sub(1, 1) .. "+)%s*$")
        if close and #close >= #fence then break end
        local strip = math.min(fence_indent, indent_of(lines[i].text))
        code[#code + 1] = { text = lines[i].text:sub(strip + 1), src = lines[i].src }
        i = i + 1
      end
      i = i + 1
      blocks[#blocks + 1] = { kind = "code", src = src, lines = code, info = info }
    elseif indent_of(text) >= 4 then
      local code = {}
      while i <= #lines and (indent_of(lines[i].text) >= 4 or lines[i].text:find("^%s*$")) do
        code[#code + 1] = { text = lines[i].text:sub(5), src = lines[i].src }
        i = i + 1
      end
      while code[#code].text:find("^%s*$") do code[#code] = nil end
      blocks[#blocks + 1] = { kind = "code", src = src, lines = code }
    elseif level then
      blocks[#blocks + 1] = { kind = "heading", src = src, level = level, text = title }
      i = i + 1
    elseif is_rule(text) then
      blocks[#blocks + 1] = { kind = "rule", src = src }
      i = i + 1
    elseif text:find("^ ? ? ?>") then
      local inner = {}
      while i <= #lines do
        local quoted = lines[i].text:match("^ ? ? ?> ?(.*)$")
        if not quoted then
          if lines[i].text:find("^%s*$") or starts_block(lines[i].text) or list_marker(lines[i].text) then break end
          quoted = lines[i].text
        end
        inner[#inner + 1] = { text = quoted, src = lines[i].src }
        i = i + 1
      end
      local callout = inner[1].text:match("^%[!(%a+)%]")
      if callout then
        local custom = inner[1].text:match("^%[!%a+%][-+]?%s*(.-)%s*$")
        table.remove(inner, 1)
        blocks[#blocks + 1] = { kind = "quote", src = src, callout = callout:lower(), title = custom ~= "" and custom or nil, blocks = parse(inner) }
      else
        blocks[#blocks + 1] = { kind = "quote", src = src, blocks = parse(inner) }
      end
    elseif marker then
      blocks[#blocks + 1], i = parse_list(lines, i, marker)
    elseif text:find("^ ? ? ?<!%-%-") then
      while i <= #lines and not lines[i].text:find("-->", 1, true) do i = i + 1 end
      i = i + 1
    elseif text:find("|", 1, true) and lines[i + 1] and table_alignment(lines[i + 1].text)
      and #table_alignment(lines[i + 1].text) == #split_row(text) then
      local t = { kind = "table", src = src, align = table_alignment(lines[i + 1].text), rows = { { cells = split_row(text), src = src } } }
      i = i + 2
      while i <= #lines and lines[i].text:find("|", 1, true) and not starts_block(lines[i].text) do
        t.rows[#t.rows + 1] = { cells = split_row(lines[i].text), src = lines[i].src }
        i = i + 1
      end
      blocks[#blocks + 1] = t
    else
      local parts, underline = {}, nil
      while i <= #lines do
        local s = lines[i].text
        if s:find("^%s*$") then break end
        if #parts > 0 then
          underline = s:match("^ ? ? ?(=+)%s*$") or s:match("^ ? ? ?(%-+)%s*$")
          if underline then
            i = i + 1
            break
          end
          local m = list_marker(s)
          -- Only a list that starts at 1 can interrupt a paragraph.
          if starts_block(s) or (m and m.text ~= "" and (not m.number or m.number == 1)) then break end
        end
        parts[#parts + 1] = s:match("^%s*(.*)$")
        i = i + 1
      end
      local joined = table.concat(parts, "\n"):gsub("%s+$", "")
      if underline then
        blocks[#blocks + 1] = { kind = "heading", src = src, level = underline:sub(1, 1) == "=" and 1 or 2, text = joined }
      else
        blocks[#blocks + 1] = { kind = "paragraph", src = src, text = joined }
      end
    end
  end
  return blocks
end

-- --------------------------------------------------------------------- layout

local function style_name(node, base)
  if node.code then return "code" end
  local name = base or ""
  if node.bold then name = name .. "+bold" end
  if node.italic then name = name .. "+italic" end
  if node.strike then name = name .. "+strike" end
  if node.link then name = name .. "+link" end
  return name
end

local function cut(s, width)
  local head = rex.text.truncate(s, width)
  if head == "" then head = s:match("^[%z\1-\127\194-\244][\128-\191]*") or s:sub(1, 1) end
  return head, s:sub(#head + 1)
end

-- Wraps inline nodes into lines of pieces, breaking at spaces.
local function wrap(nodes, width, base, resolve)
  local lines, line, used = {}, {}, 0
  local word, word_width, space = {}, 0, nil
  local function push(pieces, text, style, target)
    local last = pieces[#pieces]
    if last and last.style == style and last.target == target then
      last.text = last.text .. text
    else
      pieces[#pieces + 1] = { text = text, style = style, target = target, link = target and resolve(target.dest) }
    end
  end
  local function end_line(join)
    lines[#lines + 1] = line
    line, used = { join = join or " " }, 0
  end
  local function end_word()
    if #word == 0 then return end
    local gap = (space and used > 0) and 1 or 0
    if used > 0 and used + gap + word_width > width then
      end_line()
      gap = 0
    end
    if gap == 1 then
      push(line, " ", space.style, space.target)
      used = used + 1
    end
    for _, piece in ipairs(word) do
      local text = piece.text
      while used + width_of(text) > width do
        local head, tail = "", text
        if width - used > 0 then head, tail = cut(text, width - used) end
        if used > 0 and used + width_of(head) > width then head, tail = "", text end
        if head ~= "" then push(line, head, piece.style, piece.target) end
        end_line(head ~= "" and "" or nil)
        text = tail
        if text == "" then break end
      end
      if text ~= "" then
        push(line, text, piece.style, piece.target)
        used = used + width_of(text)
      end
    end
    word, word_width, space = {}, 0, nil
  end
  for _, node in ipairs(nodes) do
    if node.br then
      end_word()
      end_line()
      space = nil
    else
      local style, target = style_name(node, base), node.link
      for blank, text in node.text:gmatch("(%s*)(%S*)") do
        if blank ~= "" then
          end_word()
          space = { style = style, target = target }
        end
        if text ~= "" then
          push(word, text, style, target)
          word_width = word_width + width_of(text)
        end
      end
    end
  end
  end_word()
  if #line > 0 or #lines == 0 then end_line() end
  return lines
end

-- True when a column has had to become narrower than most words.
local function squeezed(widths, wanted)
  for c, width in ipairs(widths) do
    if width < 8 and width < wanted[c] then return true end
  end
  return false
end

local CALLOUT_STYLE = {
  note = "blue", info = "blue", tip = "green", success = "green", important = "magenta",
  warning = "yellow", caution = "red", danger = "red", bug = "red",
}

local BULLETS = { "•", "◦", "▪" }

-- The name GitHub gives a heading, which is what "#section" links use.
local function anchor_of(nodes, seen)
  local text = {}
  for _, node in ipairs(nodes) do text[#text + 1] = node.text or " " end
  local slug = table.concat(text):lower():gsub("[^%w%s_\128-\255-]", ""):gsub("%s", "-")
  local count = seen[slug]
  seen[slug] = (count or 0) + 1
  return count and (slug .. "-" .. count) or slug
end

local function layout(blocks, width, refs, resolve)
  local anchors = {}
  local out = {}
  local prefix = {} -- pieces that start every line, such as a quote's bar
  local marker      -- replaces the last prefix piece on the next line only

  local function emit(pieces, src, extra)
    pause()
    local line = { src = src, lead = #prefix, join = pieces.join }
    for i, p in ipairs(prefix) do line[i] = p end
    if marker then
      line[#prefix] = marker
      marker = nil
    end
    for _, p in ipairs(pieces) do line[#line + 1] = p end
    if extra then for k, v in pairs(extra) do line[k] = v end end
    out[#out + 1] = line
  end

  local render_blocks

  -- Copies the pieces of one line of a cell, marked as part of that cell.
  local function cell_pieces(pieces, content, cell)
    for i, p in ipairs(content) do
      pieces[#pieces + 1] = {
        text = p.text, style = p.style, link = p.link, target = p.target,
        cell = cell, join = i == 1 and content.join or nil,
      }
    end
  end

  -- Shows each row as a list of "column  value" lines, for a table that is too
  -- wide for the pane.
  local function render_stacked(t, cells, avail)
    local label_width = 1
    for _, nodes in ipairs(cells[1]) do
      local w = 0
      for _, n in ipairs(nodes) do w = w + width_of(n.text or " ") end
      label_width = math.max(label_width, w)
    end
    label_width = math.min(label_width, math.max(3, math.floor(avail / 3)))
    for r = 2, #cells do
      if r > 2 then emit({ { text = ("─"):rep(avail), style = "faint", pad = true } }, t.rows[r].src) end
      for c, nodes in ipairs(cells[r]) do
        if #nodes > 0 then
          local label = wrap(cells[1][c], label_width, "+bold", resolve)
          local value = wrap(nodes, math.max(1, avail - label_width - 2), nil, resolve)
          local label_cell, value_cell = {}, {}
          for h = 1, math.max(#label, #value) do
            local pieces, w = {}, 0
            for _, p in ipairs(label[h] or {}) do w = w + width_of(p.text) end
            cell_pieces(pieces, label[h] or {}, label_cell)
            pieces[#pieces + 1] = { text = (" "):rep(label_width - w + 2), style = "", pad = true }
            cell_pieces(pieces, value[h] or {}, value_cell)
            emit(pieces, t.rows[r].src)
          end
        end
      end
    end
  end

  local function render_table(t, avail)
    local columns = #t.align
    local cells, widths = {}, {}
    for c = 1, columns do widths[c] = 1 end
    for r, row in ipairs(t.rows) do
      cells[r] = {}
      for c = 1, columns do
        local nodes = inline(row.cells[c] or "", refs)
        cells[r][c] = nodes
        local w, widest = 0, 0
        for _, n in ipairs(nodes) do
          if n.br then w = 0 else w = w + width_of(n.text) end
          widest = math.max(widest, w)
        end
        widths[c] = math.max(widths[c], widest)
      end
    end
    local wanted = { table.unpack(widths) }
    -- Take space from the widest column until the table fits.
    local room = math.max(columns * 3, avail - (columns - 1) * 3)
    local total = 0
    for c = 1, columns do total = total + widths[c] end
    while total > room do
      local widest = 1
      for c = 2, columns do if widths[c] > widths[widest] then widest = c end end
      if widths[widest] <= 3 then break end
      widths[widest] = widths[widest] - 1
      total = total - 1
    end
    -- Columns this narrow would break words into bits.
    if total > room or squeezed(widths, wanted) then
      if #t.rows > 1 then return render_stacked(t, cells, avail) end
    end
    for r, row in ipairs(t.rows) do
      local wrapped, height = {}, 1
      for c = 1, columns do
        wrapped[c] = wrap(cells[r][c], widths[c], r == 1 and "+bold" or nil, resolve)
        height = math.max(height, #wrapped[c])
      end
      for h = 1, height do
        local pieces = {}
        for c = 1, columns do
          local content, w = wrapped[c][h] or {}, 0
          for _, p in ipairs(content) do w = w + width_of(p.text) end
          local pad = math.max(0, widths[c] - w)
          local before = t.align[c] == "right" and pad or t.align[c] == "center" and math.floor(pad / 2) or 0
          if c > 1 then pieces[#pieces + 1] = { text = " │ ", style = "faint", pad = true } end
          if before > 0 then pieces[#pieces + 1] = { text = (" "):rep(before), style = "", pad = true } end
          cell_pieces(pieces, content, cells[r][c])
          if pad > before then pieces[#pieces + 1] = { text = (" "):rep(pad - before), style = "", pad = true } end
        end
        emit(pieces, row.src)
      end
      if r == 1 then
        local bars = {}
        for c = 1, columns do bars[c] = ("─"):rep(widths[c]) end
        emit({ { text = table.concat(bars, "─┼─"), style = "faint", pad = true } }, row.src)
      end
    end
  end

  local function render_list(list, avail, depth)
    local number = list.start
    local gutter = 2
    if number then gutter = #tostring(number + #list.items - 1) + 2 end
    for i, item in ipairs(list.items) do
      if i > 1 and list.loose then emit({}, item.src) end
      prefix[#prefix + 1] = { text = (" "):rep(gutter), style = "" }
      if item.task == "done" then
        marker = { text = "✓ " .. (" "):rep(gutter - 2), style = "green" }
      elseif item.task then
        marker = { text = "☐ " .. (" "):rep(gutter - 2), style = "faint" }
      elseif number then
        local label = tostring(number + i - 1) .. "."
        marker = { text = (" "):rep(gutter - 1 - #label) .. label .. " ", style = "faint" }
      else
        marker = { text = BULLETS[math.min(depth, #BULLETS)] .. " ", style = "accent" }
      end
      if #item.blocks == 0 then emit({}, item.src) end
      render_blocks(item.blocks, avail - gutter, depth, not list.loose)
      prefix[#prefix] = nil
    end
  end

  render_blocks = function(list, avail, depth, tight)
    avail = math.max(8, avail)
    for i, b in ipairs(list) do
      if i > 1 and not (tight and (b.kind == "list" or b.kind == "paragraph")) then
        emit({}, b.src)
        -- A little more air before a new top-level section.
        if b.kind == "heading" and b.level <= 2 and list[i - 1].kind ~= "heading" then emit({}, b.src) end
      end
      if b.kind == "paragraph" then
        for _, line in ipairs(wrap(inline(b.text, refs), avail, nil, resolve)) do emit(line, b.src) end
      elseif b.kind == "heading" then
        local nodes = inline(b.text, refs)
        local anchor = anchor_of(nodes, anchors)
        local wrapped = wrap(nodes, avail, "h" .. b.level, resolve)
        for n, line in ipairs(wrapped) do emit(line, b.src, n == 1 and { anchor = anchor } or nil) end
        if b.level == 1 then emit({ { text = ("─"):rep(avail), style = "faint" } }, b.src) end
      elseif b.kind == "rule" then
        emit({ { text = ("─"):rep(avail), style = "faint" } }, b.src)
      elseif b.kind == "code" then
        local inner = avail - 2
        if b.info and b.info ~= "" then
          local label = rex.text.truncate(b.info, inner)
          emit({ { text = rex.text.pad(" " .. label, avail), style = "codelabel" } }, b.src)
        end
        if #b.lines == 0 then emit({ { text = (" "):rep(avail), style = "code" } }, b.src) end
        for _, line in ipairs(b.lines) do
          local rest, join = line.text, nil
          repeat
            local head = rest
            if width_of(rest) > inner then
              head, rest = cut(rest, inner)
              -- Break after a space when there is one in the second half.
              local upto = head:match("^.*%s()%S+$")
              if upto and upto > #head / 2 and rest:find("^%S") then
                head, rest = head:sub(1, upto - 1), head:sub(upto) .. rest
              end
            else
              rest = ""
            end
            emit({
              { text = " ", style = "code", pad = true },
              { text = head, style = "code" },
              { text = (" "):rep(avail - 1 - width_of(head)), style = "code", pad = true },
              join = join,
            }, line.src)
            join = ""
          until rest == ""
        end
      elseif b.kind == "quote" then
        local color = b.callout and (CALLOUT_STYLE[b.callout] or "blue") or "faint"
        prefix[#prefix + 1] = { text = "▎ ", style = color }
        if b.callout then
          local title = b.title or (b.callout:sub(1, 1):upper() .. b.callout:sub(2))
          for _, line in ipairs(wrap(inline(title, refs), avail - 2, color .. "+bold", resolve)) do emit(line, b.src) end
        end
        render_blocks(b.blocks, avail - 2, depth, false)
        prefix[#prefix] = nil
      elseif b.kind == "list" then
        render_list(b, avail, depth + 1)
      elseif b.kind == "table" then
        render_table(b, avail)
      end
    end
  end

  render_blocks(blocks, width, 0, false)
  return out
end

function M.parse(text, on_pause)
  pause = on_pause or function() end
  text = text:gsub("^\239\187\191", ""):gsub("\r\n?", "\n"):gsub("[%z\1-\8\11-\31\127]", "")
  local lines, refs, n = {}, {}, 0
  local fence
  for line in (text .. "\n"):gmatch("(.-)\n") do
    n = n + 1
    pause()
    while line:find("\t", 1, true) do
      line = line:gsub("^([^\t]*)\t", function(before) return before .. (" "):rep(4 - width_of(before) % 4) end)
    end
    local here = fence_of(line)
    if fence then
      if here and here:sub(1, #fence) == fence then fence = nil end
    else
      fence = here
    end
    local label, dest = line:match("^ ? ? ?%[([^%]^][^%]]*)%]:%s*<?([^%s>]+)")
    if label and not fence then
      refs[label:lower()] = refs[label:lower()] or dest
    else
      lines[#lines + 1] = { text = line, src = n }
    end
  end
  -- Leave out the settings block that some tools put at the top of a file.
  if lines[1] and lines[1].text:find("^%-%-%-%s*$") then
    for i = 2, #lines do
      if lines[i].text:find("^%-%-%-%s*$") then
        if i > 2 and lines[2].text:find("^[%w_-]+:") then
          for _ = 1, i do table.remove(lines, 1) end
        end
        break
      end
    end
  end
  return { blocks = parse(lines), refs = refs }
end

function M.layout(doc, width, resolve, on_pause)
  pause = on_pause or function() end
  return layout(doc.blocks, width, doc.refs, resolve)
end

return M
