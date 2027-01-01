-- Markdown: shows a Markdown file as formatted text.
--
--   rex block new com.guillechuma.markdown.viewer '{"path":"~/notes/plan.md"}'
--
-- Give it a folder to list the Markdown files inside, newest first. With no
-- path, it lists the folder in the settings. The page updates by itself when the file
-- changes. This block only reads files.
--
-- Keys follow Neovim where they can: counts such as 5j, gg and G, ctrl+d and
-- ctrl+u, and / or ? to search with n and N. KEYS below lists them all.
--
-- Press tab to select a link and enter to follow it. Markdown files open here,
-- other files open in Rex's viewer, and web pages open in the browser of the
-- device that pressed the key.

local render = require("markdown.render")

-- To change these, return the ones you want from a file named
-- markdown_settings.lua next to your Rex init.lua. See the README.
local DEFAULTS = {
  folder = "~/Documents", -- listed when the block is opened without a path
  width = 100,            -- widest text, since long lines are hard to read
  depth = 6,              -- how many folders deep to look for files
  skip = { "node_modules", "target", "vendor", "dist", "build", "site-packages", ".*" },
}

local CHECK_SECONDS = 2 -- how often to look for changes to the file
local MAX_BYTES = 5 * 1024 * 1024 -- a file this big needs about 800 MB of memory
local LIST_LIMIT = 20000
local MATCH_LIMIT = 50000

local settings = {}

-- Runs each time a pane opens, so a changed file needs no reload.
local function read_settings()
  for name, value in pairs(DEFAULTS) do settings[name] = value end
  package.loaded.markdown_settings = nil
  local ok, yours = pcall(require, "markdown_settings")
  if not ok then
    -- Most people have no such file. Anything else is a mistake inside it.
    if not tostring(yours):find("module '?markdown_settings'? not found") then
      rex.log("markdown_settings.lua was ignored: " .. tostring(yours))
    end
    return
  end
  if type(yours) ~= "table" then
    rex.log("markdown_settings.lua was ignored: it must return a table")
    return
  end
  for name, value in pairs(yours) do
    if settings[name] == nil then
      rex.log("markdown_settings.lua: there is no setting called " .. tostring(name))
    elseif type(value) ~= type(settings[name]) then
      rex.log(("markdown_settings.lua: %s must be a %s"):format(name, type(settings[name])))
    else
      settings[name] = value
    end
  end
end

local style = rex.tui.style
local GRAY = { light = "#eeeeee", dark = "#2b2b2b" }
local LINK = { light = "blue", dark = "bright_blue" }
local BASE = {
  [""] = {},
  faint = { dim = true },
  accent = { fg = "blue" },
  code = { bg = GRAY },
  codelabel = { bg = GRAY, dim = true, italic = true },
  h1 = { bold = true },
  h2 = { bold = true, fg = "blue" },
  h3 = { bold = true, fg = "cyan" },
  h4 = { bold = true },
  h5 = { bold = true, dim = true },
  h6 = { bold = true, dim = true },
  blue = { fg = "blue" }, green = { fg = "green" }, magenta = { fg = "magenta" },
  yellow = { fg = "yellow" }, red = { fg = "red" },
}
local bold, dim, reverse = style({ bold = true }), style({ dim = true }), style({ reverse = true })

local MARKS = {
  match = { bg = { light = "#ffe9a8", dark = "#6b5300" }, fg = { light = "#000000", dark = "#ffffff" }, dim = false },
  current = { bg = "yellow", fg = "black", dim = false },
}

local styles = {}
local function style_for(name, link, mark)
  local key = name .. "\0" .. (link or "") .. "\0" .. (mark or "")
  if not styles[key] then
    local spec = {}
    for k, v in pairs(BASE[name:match("^[^+]*")] or {}) do spec[k] = v end
    if name:find("+bold", 1, true) then spec.bold = true end
    if name:find("+italic", 1, true) then spec.italic = true end
    if name:find("+strike", 1, true) then spec.strikethrough = true end
    if name:find("+link", 1, true) then
      spec.fg, spec.underline = LINK, true
    end
    if link then spec.link = link end
    for k, v in pairs(MARKS[mark] or {}) do spec[k] = v end
    styles[key] = style(spec)
  end
  return styles[key]
end

-- ---------------------------------------------------------------------- files

local function expand(path)
  if path == "~" or path:sub(1, 2) == "~/" then return rex.fs.home_dir() .. path:sub(2) end
  return path
end

local function short(path)
  local home = rex.fs.home_dir()
  if path:sub(1, #home + 1) == home .. "/" then return "~" .. path:sub(#home + 1) end
  return path
end

local function hostname()
  local result = rex.exec({ "/bin/hostname" }, { timeout = 2 })
  return result and result.ok and result.stdout:match("%S+") or ""
end

local function escape_url(path)
  return (path:gsub("[^%w%-%._~/]", function(c) return ("%%%02X"):format(c:byte()) end))
end

-- Rex stops a block that takes 250 ms to draw, or 1 second for anything else.
-- Formatting a big file takes longer, so it is done in turns. The page changes
-- when all of it is ready.
local deadline = 0
local function pause()
  if rex.time.now() > deadline then coroutine.yield() end
end

local function continue_job(self, seconds)
  local job = self.cache.job
  if not job then return end
  deadline = rex.time.now() + seconds
  local ok, err = coroutine.resume(job)
  if not ok then
    local what = self.state.path and "This file" or "This folder"
    rex.log("could not show " .. tostring(self.state.path or self.state.folder) .. ": " .. tostring(err))
    self.cache.job, self.cache.lines, self.cache.error = nil, nil, what .. " could not be shown."
  elseif coroutine.status(job) == "dead" then
    self.cache.job = nil
  else
    self:after(0.01, function()
      if self.cache.job ~= job then return end
      continue_job(self, 0.15)
      self:redraw()
    end)
  end
end

local layout_page

-- Reads the file, and formats it once the width of the pane is known.
local function load_file(self)
  local path = self.state.path
  local info = rex.fs.stat(path)
  local text, err
  if not info then
    err = "This file does not exist."
  elseif info.size and info.size > MAX_BYTES then
    err = "This file is too big to show here."
  else
    text, err = rex.fs.read(path)
  end
  self.cache.stamp = info and (tostring(info.mtime) .. ":" .. tostring(info.size)) or "missing"
  if not text then
    self.cache.job, self.cache.doc, self.cache.lines = nil, nil, nil
    self.cache.error = err or "This file could not be read."
    return
  end
  self.cache.error = nil
  self.cache.job = coroutine.create(function()
    self.cache.doc = render.parse(text, pause)
    if self.cache.width then layout_page(self) end
  end)
  continue_job(self, 0.15)
end

local function check_file(self)
  if not self.state.path then return end
  local info = rex.fs.stat(self.state.path)
  local stamp = info and (tostring(info.mtime) .. ":" .. tostring(info.size)) or "missing"
  if stamp ~= self.cache.stamp then
    load_file(self)
    self:redraw()
  end
end

local function load_list(self)
  local folder = self.state.folder
  local argv = { "/usr/bin/find", "-L", folder, "-maxdepth", tostring(math.floor(settings.depth)), "-mindepth", "1", "(" }
  argv[#argv + 1] = "-false"
  for _, name in ipairs(settings.skip) do
    argv[#argv + 1] = "-o"
    argv[#argv + 1] = "-name"
    argv[#argv + 1] = name
  end
  for _, arg in ipairs({ ")", "-prune", "-o", "-type", "f", "(", "-iname", "*.md", "-o", "-iname", "*.markdown", ")", "-print" }) do
    argv[#argv + 1] = arg
  end
  -- find also reports folders it may not read, so use whatever it printed.
  local result, err = rex.exec(argv, { timeout = 15 })
  -- A folder can hold thousands of files, so read their dates in turns.
  self.cache.job = coroutine.create(function()
    local files = {}
    for path in ((result and result.stdout) or ""):gmatch("[^\n]+") do
      pause()
      local info = rex.fs.stat(path)
      if info then files[#files + 1] = { path = path, name = path:sub(#folder + 2), mtime = info.mtime or 0 } end
    end
    table.sort(files, function(a, b)
      if a.mtime ~= b.mtime then return a.mtime > b.mtime end
      return a.name < b.name
    end)
    for i = #files, LIST_LIMIT + 1, -1 do files[i] = nil end
    self.cache.files = files
    self.cache.error = not result and err or nil
  end)
  continue_job(self, 0.15)
end

local function show_file(self, path)
  self.state.path, self.state.top = path, 1
  self.cache.doc, self.cache.lines, self.cache.link = nil, nil, nil
  self.cache.match, self.cache.marked = nil, false
  self:set_title(path:match("[^/]+$"))
  load_file(self)
end

local function show_list(self)
  self.state.path, self.cache.lines, self.cache.doc, self.cache.job = nil, nil, nil, nil
  self.state.history, self.cache.link = nil, nil
  self.cache.match, self.cache.marked = nil, false
  self:set_title("Markdown")
  self:after(0, function()
    if self.state.path then return end
    load_list(self)
    self:redraw()
  end)
end

local function unescape(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- Splits an address as written in the file into a web address, or a file path
-- and the section inside it. A link to a section of this page has no path.
local function read_dest(self, dest)
  if dest:find("^%a[%w+.-]+:") then
    return { url = (dest:find("^https?:") or dest:find("^mailto:")) and dest or nil }
  end
  local path, section = unescape(dest:gsub("[#?].*$", "")), dest:match("#(.*)$")
  section = section and unescape(section):lower()
  if path == "" then return { section = section or "" } end
  if path:sub(1, 1) ~= "/" then
    path = (self.state.path:match("^(.*)/[^/]*$") or "") .. "/" .. path
  end
  path = path:gsub("/%./", "/")
  local count
  repeat path, count = path:gsub("/[^/]+/%.%./", "/", 1) until count == 0
  return { path = path, section = section }
end

local function link_resolver(self)
  return function(dest)
    local to = read_dest(self, dest)
    return to.url or to.path and "file://" .. (self.cache.host or "") .. escape_url(to.path) or nil
  end
end

-- ------------------------------------------------------------------ scrolling

local function last_top(self)
  return math.max(1, #(self.cache.lines or {}) - (self.cache.rows or 1) + 1)
end

local function scroll_to(self, top)
  self.state.top = math.max(1, math.min(top, last_top(self)))
end

local function selected_index(self)
  return math.max(1, math.min(self.state.selected or 1, #(self.cache.files or {})))
end

local function move(self, by)
  if self.state.path then
    scroll_to(self, (self.state.top or 1) + by)
  else
    self.state.selected = selected_index(self) + by
    self.state.selected = selected_index(self)
  end
end

local function page(self, part)
  return math.max(1, math.floor(((self.cache.rows or 10) - 1) * part))
end

-- Goes to a line of the file, or to a file by its number in the list.
local function go_to_line(self, number)
  if not self.state.path then
    self.state.selected = number
    self.state.selected = selected_index(self)
    return
  end
  local best
  for i, line in ipairs(self.cache.lines or {}) do
    if line.src > number then break end
    -- Skip the empty lines above a paragraph, which count as part of it.
    if #line > line.lead and (not best or line.src > self.cache.lines[best].src) then best = i end
  end
  scroll_to(self, best or 1)
end

local function next_heading(self, direction)
  local lines, i = self.cache.lines, (self.state.top or 1) + direction
  while lines and lines[i] do
    if lines[i].anchor then return scroll_to(self, i) end
    i = i + direction
  end
  if direction < 0 then scroll_to(self, 1) end
end

-- ---------------------------------------------------------------------- links

-- Lists the links on the page in order, with the first and last line of each.
local function find_links(lines)
  local links, index = {}, {}
  for i, line in ipairs(lines) do
    pause()
    for _, piece in ipairs(line) do
      local target = piece.target
      if target and index[target] then
        links[index[target]].last = i
      elseif target then
        links[#links + 1] = { target = target, first = i, last = i }
        index[target] = #links
      end
    end
  end
  return links
end

-- Picks the next item with a `first` and `last` line, and scrolls to it. When
-- the current one is off the screen, starts from what is on the screen.
local function step(self, items, current, direction)
  local top, rows = self.state.top or 1, self.cache.rows or 1
  local function visible(item) return item and item.last >= top and item.first < top + rows end
  local pick
  if visible(items[current]) then
    pick = (current - 1 + direction) % #items + 1
  else
    for n = 1, #items do
      local i = direction > 0 and n or #items - n + 1
      if direction > 0 and items[i].last >= top or direction < 0 and items[i].first < top + rows then
        pick = i
        break
      end
    end
    pick = pick or (direction > 0 and 1 or #items)
  end
  if not visible(items[pick]) or items[pick].last >= top + rows then
    scroll_to(self, items[pick].first - math.floor(rows / 3))
  end
  return pick
end

local function select_link(self, direction)
  local links = self.cache.links or {}
  if #links == 0 then
    self.cache.message = self.cache.doc and "No links on this page" or nil
    return
  end
  self.cache.link = step(self, links, self.cache.link, direction)
end

local function go_to_section(self, section)
  if section == "" then
    scroll_to(self, 1)
    return true
  end
  for i, line in ipairs(self.cache.lines or {}) do
    if line.anchor == section then
      scroll_to(self, i)
      return true
    end
  end
  return false
end

local function remember_place(self)
  local history = self.state.history or {}
  history[#history + 1] = { path = self.state.path, top = self.state.top or 1, link = self.cache.link }
  if #history > 50 then table.remove(history, 1) end
  self.state.history = history
end

local function go_back(self)
  local history = self.state.history or {}
  local place = table.remove(history)
  if not place then return show_list(self) end
  self.state.history = history
  if place.path ~= self.state.path then show_file(self, place.path) end
  self.state.top, self.cache.link = place.top, place.link
end

local function open_url(self, url, client_id)
  local ok, result, err = pcall(rex.call, "client.perform", {
    client_id = client_id, action = "client.url.open", args = { url = url },
  })
  if ok and result then
    self.cache.message = "Opened in your browser"
  else
    rex.log("could not open a link on the client: " .. tostring(ok and err or result))
    self:copy(url)
    self.cache.message = "Could not open the link here, so it was copied"
  end
end

local function follow_link(self, client_id)
  local link = (self.cache.links or {})[self.cache.link]
  if not link then return end
  local to = read_dest(self, link.target.dest)
  if to.url then return open_url(self, to.url, client_id) end
  if to.section and not to.path then
    local top = self.state.top
    remember_place(self)
    if go_to_section(self, to.section) then
      self.cache.link = nil
    else
      table.remove(self.state.history)
      self.state.top, self.cache.message = top, "There is no section called #" .. to.section
    end
    return
  end
  if not to.path then
    self.cache.message = "This kind of link can't be opened here"
    return
  end
  local info = rex.fs.stat(to.path)
  local name = to.path:match("[^/]+/?$") or to.path
  if not info then
    self.cache.message = name .. " does not exist"
  elseif info.kind ~= "directory" and (to.path:lower():find("%.md$") or to.path:lower():find("%.markdown$")) then
    remember_place(self)
    self.cache.section = to.section
    show_file(self, to.path)
  else
    local ok, result, err = pcall(rex.session.open_items, {
      opener = self.id,
      items = { { kind = info.kind == "directory" and "directory" or "file", path = to.path } },
    })
    if not (ok and result) then self.cache.message = "Could not open " .. name .. ": " .. tostring(ok and err or result) end
  end
end

-- --------------------------------------------------------------------- search

-- Makes letters small without changing how many bytes they take.
local function fold(s)
  return (s:lower():gsub("\195([\128-\150\152-\158])", function(c) return "\195" .. string.char(c:byte() + 32) end))
end

-- Capitals only matter when the search has some.
local function finder(text)
  local exact = fold(text) ~= text
  return function(s, from)
    return (exact and s or fold(s)):find(text, from, true)
  end
end

-- Joins each paragraph and table cell back into one text, so that a match can
-- cross lines. `parts` says which line and piece each stretch of it is from.
-- Runs inside a job.
local function find_texts(lines)
  local texts, cells, whole = {}, {}, nil
  local function start()
    local text = { words = {}, parts = {}, size = 0 }
    texts[#texts + 1] = text
    return text
  end
  local function add(text, words)
    text.words[#text.words + 1] = words
    text.size = text.size + #words
  end
  for i, line in ipairs(lines) do
    pause()
    if not line.join then
      whole = nil
    elseif whole then
      add(whole, line.join)
    end
    for p = line.lead + 1, #line do
      local piece = line[p]
      local text
      if piece.cell then
        text = cells[piece.cell] or start()
        cells[piece.cell] = text
        if piece.join and text.size > 0 then add(text, piece.join) end
      elseif not piece.pad then
        whole = whole or start()
        text = whole
      end
      if text then
        text.parts[#text.parts + 1] = { line = i, piece = p, from = text.size + 1, to = text.size + #piece.text }
        add(text, piece.text)
      end
    end
  end
  for _, text in ipairs(texts) do
    pause()
    text.text, text.words = table.concat(text.words), nil
  end
  return texts
end

-- Returns the matches in order, each with its first and last line. On a page,
-- the second result says what to colour: marks[line][piece] = { {from, to, match} }.
local function find_matches(self)
  local text = self.cache.typing and self.cache.typing.text or self.cache.search and self.cache.search.text or ""
  local source = self.state.path and (self.cache.lines or {}) or (self.cache.files or {})
  local found = self.cache.found
  if found and found.text == text and found.source == source then return found.matches, found.marks end
  local matches, marks = {}, {}
  if text ~= "" and self.state.path then
    local find = finder(text)
    for _, whole in ipairs(self.cache.texts or {}) do
      local from, to = find(whole.text, 1)
      local first = 1
      while from and #matches < MATCH_LIMIT do
        local match = {}
        while whole.parts[first] and whole.parts[first].to < from do first = first + 1 end
        local p = first
        while whole.parts[p] and whole.parts[p].from <= to do
          local part = whole.parts[p]
          match.first, match.last = match.first or part.line, part.line
          marks[part.line] = marks[part.line] or {}
          local list = marks[part.line][part.piece] or {}
          marks[part.line][part.piece] = list
          list[#list + 1] = {
            from = math.max(from, part.from) - part.from + 1,
            to = math.min(to, part.to) - part.from + 1,
            match = #matches + 1,
          }
          p = p + 1
        end
        if match.first then matches[#matches + 1] = match end
        from, to = find(whole.text, to + 1)
      end
    end
  elseif text ~= "" then
    local find = finder(text)
    for i, file in ipairs(source) do
      if find(file.name, 1) then matches[#matches + 1] = { first = i, last = i } end
    end
  end
  self.cache.found = { text = text, source = source, matches = matches, marks = marks }
  return matches, marks
end

local function go_to_match(self, direction)
  local matches = find_matches(self)
  if #matches == 0 then
    self.cache.match = nil
    return false
  end
  if self.state.path then
    self.cache.match = step(self, matches, self.cache.match, direction)
    return true
  end
  local at, pick = selected_index(self), nil
  for n = 1, #matches do
    local i = direction > 0 and n or #matches - n + 1
    if direction > 0 and matches[i].first > at or direction < 0 and matches[i].first < at then
      pick = i
      break
    end
  end
  self.cache.match = pick or (direction > 0 and 1 or #matches)
  self.state.selected = matches[self.cache.match].first
  return true
end

local function next_match(self, direction, count)
  local search = self.cache.search
  if not search then
    self.cache.message = "Press / to search"
    return
  end
  self.cache.marked, self.cache.link = true, nil
  for _ = 1, math.min(count or 1, math.max(1, #find_matches(self))) do
    if not go_to_match(self, direction * search.direction) then
      self.cache.message, self.cache.marked = "Not found: " .. search.text, false
      return
    end
  end
end

local function start_search(self, direction)
  self.cache.typing = {
    text = "", direction = direction,
    top = self.state.top, selected = self.state.selected, match = self.cache.match, marked = self.cache.marked,
  }
  self.cache.link = nil
end

-- Shows the first match for what is typed so far, from where the search began.
local function type_search(self, text)
  local typing = self.cache.typing
  typing.text = text
  self.state.top, self.state.selected, self.cache.match = typing.top, typing.selected, nil
  if text ~= "" then go_to_match(self, typing.direction) end
end

local function cancel_search(self)
  local typing = self.cache.typing
  self.cache.typing = nil
  self.state.top, self.state.selected = typing.top, typing.selected
  self.cache.match, self.cache.marked = typing.match, typing.marked
end

local function finish_search(self)
  local typing = self.cache.typing
  local text = typing.text
  if text == "" then
    -- As in Neovim, an empty search repeats the last one.
    cancel_search(self)
    if self.cache.search then
      self.cache.search = { text = self.cache.search.text, direction = typing.direction }
      next_match(self, 1)
    end
    return
  end
  local found = #find_matches(self) > 0
  if not found then cancel_search(self) end
  self.cache.typing = nil
  self.cache.search = { text = text, direction = typing.direction }
  self.cache.marked = found
  if not found then self.cache.message = "Not found: " .. text end
end

local function edit_search(self, event)
  local text = self.cache.typing.text
  if event.text then
    type_search(self, text .. event.text)
  elseif event.key == "esc" or event.key == "ctrl+c" or event.key == "backspace" and text == "" then
    cancel_search(self)
  elseif event.key == "backspace" then
    type_search(self, (text:gsub("[^\128-\191][\128-\191]*$", "")))
  elseif event.key == "ctrl+w" then
    type_search(self, (text:gsub("%S*%s*$", "")))
  elseif event.key == "ctrl+u" then
    type_search(self, "")
  end
end

-- Runs inside a job.
function layout_page(self)
  local width, lines
  repeat -- again if the pane was resized meanwhile
    width = self.cache.width
    lines = render.layout(self.cache.doc, width, link_resolver(self), pause)
  until width == self.cache.width
  -- After a resize or an edit, stay near the same place in the file.
  local at = self.cache.lines and self.cache.lines[self.state.top or 1]
  local links, texts = find_links(lines), find_texts(lines)
  self.cache.lines, self.cache.links, self.cache.texts = lines, links, texts
  if self.cache.link and self.cache.link > #self.cache.links then self.cache.link = nil end
  if at and (self.state.top or 1) > 1 then
    for i, line in ipairs(lines) do
      if line.src >= at.src and (#line > line.lead or #at == at.lead) then
        self.state.top = i
        break
      end
    end
  end
  if self.cache.section then
    if not go_to_section(self, self.cache.section) then
      self.cache.message = "There is no section called #" .. self.cache.section
    end
    self.cache.section = nil
  end
  if self.cache.marked or self.cache.typing then find_matches(self) end
end

-- -------------------------------------------------------------------- drawing

-- Prints a text with its matches coloured, and returns the next column.
local function print_marked(frame, x, y, text, marks, current, paint)
  local at = 1
  for _, mark in ipairs(marks or {}) do
    if mark.from > at then x = frame:print(x, y, paint(text:sub(at, mark.from - 1))) end
    x = frame:print(x, y, paint(text:sub(mark.from, mark.to), mark.match == current and "current" or "match"))
    at = mark.to + 1
  end
  if at <= #text then x = frame:print(x, y, paint(text:sub(at))) end
  return x
end

local function showing_matches(self)
  return self.cache.typing and self.cache.typing.text ~= "" or not self.cache.typing and self.cache.marked
end

local function header(frame, folder, name, right)
  local room = frame.width - (right ~= "" and rex.text.width(right) + 2 or 0)
  name = rex.text.truncate(name, room)
  room = room - rex.text.width(name)
  if rex.text.width(folder) > room then
    -- Keep the end of a long path, which says the most.
    folder = room > 6 and "…" .. rex.text.truncate_left(folder, room - 1) or ""
  end
  local x = 1
  if folder ~= "" then x = frame:print(x, 1, dim(folder)) end
  frame:print(x, 1, bold(name))
  if right ~= "" then frame:print_right(1, dim(right)) end
end

local function draw_document(self, frame)
  local text_width = math.max(10, math.min(frame.width - 4, settings.width))
  self.cache.rows = math.max(1, frame.height - 4)
  if self.cache.width ~= text_width then
    self.cache.width = text_width
    if self.cache.doc and not self.cache.job then
      self.cache.job = coroutine.create(function() layout_page(self) end)
      continue_job(self, 0.08)
    end
  end
  local lines = self.cache.lines or {}
  if #lines > 0 then scroll_to(self, self.state.top or 1) end
  local top = self.state.top or 1
  local bottom = math.min(#lines, top + self.cache.rows - 1)

  local folder, name = short(self.state.path):match("^(.*/)([^/]*)$")
  local position = #lines <= self.cache.rows and "" or bottom >= #lines and "end" or math.floor(bottom / #lines * 100) .. "%"
  header(frame, folder or "", name or self.state.path, position)
  if self.cache.error then
    frame:print(3, 3, dim(self.cache.error))
  elseif not self.cache.lines then
    frame:print(3, 3, dim("Opening..."))
  elseif #lines == 0 then
    frame:print(3, 3, dim("This file is empty."))
  end
  local selected = (self.cache.links or {})[self.cache.link]
  local marks = {}
  if showing_matches(self) then _, marks = find_matches(self) end
  for i = top, bottom do
    local x = 3
    for p, piece in ipairs(lines[i]) do
      local chosen = selected and piece.target == selected.target
      x = print_marked(frame, x, i - top + 3, piece.text, marks[i] and marks[i][p], self.cache.match, function(text, mark)
        return chosen and reverse(text) or style_for(piece.style, piece.link, mark)(text)
      end)
    end
  end
end

local function age(mtime)
  local seconds = math.max(0, rex.time.now() - mtime)
  if seconds < 60 then return "now" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h" end
  return math.floor(seconds / 86400) .. "d"
end

local function draw_list(self, frame)
  local files = self.cache.files
  self.cache.rows = math.max(1, frame.height - 4)
  local selected = selected_index(self)
  header(frame, "", short(self.state.folder), files and #files > 0 and (selected .. "/" .. #files) or "")
  if self.cache.error then
    frame:print(3, 3, dim(tostring(self.cache.error)))
  elseif not files then
    frame:print(3, 3, dim("Looking for Markdown files..."))
  elseif #files == 0 then
    frame:print(3, 3, dim("No Markdown files here."))
  end
  if not files then return end
  local top = math.max(1, math.min(self.cache.list_top or 1, selected))
  if selected > top + self.cache.rows - 1 then top = selected - self.cache.rows + 1 end
  self.cache.list_top = top
  local find = showing_matches(self) and finder(self.cache.typing and self.cache.typing.text or self.cache.search.text)
  for i = top, math.min(#files, top + self.cache.rows - 1) do
    local y, when = i - top + 3, age(files[i].mtime)
    local name = files[i].name
    local room = frame.width - 10
    if rex.text.width(name) > room then name = "…" .. rex.text.truncate_left(name, room - 1) end
    if i == selected then
      frame:print(1, y, reverse(rex.text.pad("❯ " .. rex.text.pad(name, room) .. (" "):rep(6 - #when) .. when, frame.width)))
    else
      local folder = name:match("^.*/") or ""
      local from, to
      if find then from, to = find(name, 1) end
      local x = 3
      for part, text in ipairs({ folder, name:sub(#folder + 1) }) do
        local before = part == 1 and 0 or #folder
        local mark = from and { from = math.max(1, from - before), to = math.min(#text, to - before) }
        x = print_marked(frame, x, y, text, mark and mark.from <= mark.to and { mark } or nil, nil, function(s, marked)
          return style_for(part == 1 and "faint" or "", nil, marked)(s)
        end)
      end
      frame:print(frame.width - 1 - #when, y, dim(when))
    end
  end
end

local function draw_footer(self, footer)
  local typing = self.cache.typing
  local right = (self.cache.count or "") .. (self.cache.pending or "")
  if showing_matches(self) and right == "" then
    local matches = find_matches(self)
    local match = matches[self.cache.match]
    if self.state.path or not match or match.first == selected_index(self) then
      right = (self.cache.match or 0) .. "/" .. #matches .. (#matches >= MATCH_LIMIT and "+" or "")
    end
  end
  if right ~= "" and footer.width > #right + 2 then
    local corner
    footer, corner = footer:cut_right(#right + 2)
    corner:print_right(1, dim(right))
  end
  local room = footer.width
  if typing then
    local x = footer:print(1, 1, dim(typing.direction > 0 and "/" or "?"))
    x = footer:print(x, 1, rex.text.truncate_left(typing.text, math.max(1, room - 2)))
    footer:print(x, 1, reverse(" "))
  elseif self.cache.message then
    footer:print(1, 1, dim(rex.text.truncate(self.cache.message, room)))
  else
    local hints
    if self.cache.link then
      hints = { { key = "enter", label = "follow" }, { key = "tab", label = "next link" }, { key = "esc", label = "cancel" } }
    elseif self.cache.marked then
      hints = { { key = "n", label = "next" }, { key = "N", label = "previous" }, { key = "esc", label = "clear" } }
    elseif not self.state.path then
      hints = { { key = "enter", label = "open" }, { key = "/", label = "search" }, { key = "r", label = "refresh" }, { key = "q", label = "close" } }
    else
      hints = { { key = "j/k", label = "scroll" }, { key = "/", label = "search" }, { key = "[ ]", label = "section" } }
      if #(self.cache.links or {}) > 0 then hints[#hints + 1] = { key = "tab", label = "links" } end
      if #(self.state.history or {}) > 0 then hints[#hints + 1] = { key = "backspace", label = "back" } end
      hints[#hints + 1] = { key = "l", label = "files" }
      hints[#hints + 1] = { key = "q", label = "close" }
    end
    footer:hints(hints)
  end
end

-- What each key does. The names are methods of the block, below. Enter is not
-- here: Rex only says which device pressed a key when the key is on a method.
local KEYS = {
  j = "down", down = "down", ["ctrl+e"] = "down",
  k = "up", up = "up", ["ctrl+y"] = "up",
  d = "half_page_down", ["ctrl+d"] = "half_page_down",
  u = "half_page_up", ["ctrl+u"] = "half_page_up",
  space = "page_down", pgdown = "page_down", ["ctrl+f"] = "page_down",
  b = "page_up", pgup = "page_up", ["ctrl+b"] = "page_up",
  gg = "top", home = "top", G = "bottom", ["end"] = "bottom",
  ["]"] = "next_section", ["["] = "previous_section",
  ["/"] = "search", ["?"] = "search_back", n = "next_match", N = "previous_match",
  tab = "next_link", ["shift+tab"] = "previous_link",
  esc = "cancel", backspace = "back", ["ctrl+o"] = "back",
  l = "list", r = "refresh", q = "close",
}

-- Holding one of these keys does it once.
local ONCE = { search = true, search_back = true, cancel = true, back = true, list = true, refresh = true, close = true }

local block
block = {
  name = "com.guillechuma.markdown.viewer",
  title = "Markdown",
  description = "Shows a Markdown file as formatted text, or lists the Markdown files in a folder.",
  options = {
    type = "object",
    properties = {
      path = { type = "string", description = "The Markdown file or folder to show: an absolute path, or one starting with ~." },
    },
  },

  create = function(self)
    read_settings()
    self.cache.host = hostname()
    if not self.state.folder then
      local path = expand(self.options.path or settings.folder):gsub("(.)/+$", "%1")
      local info = rex.fs.stat(path)
      if info and info.kind == "directory" then
        self.state.folder = path
      else
        self.state.folder = path:match("^(.+)/[^/]*$") or "/"
        self.state.path = path
      end
    end
    if self.state.path then
      self:set_title(self.state.path:match("[^/]+$"))
      load_file(self)
    else
      show_list(self)
    end
    self:every(CHECK_SECONDS, function() check_file(self) end)
  end,

  draw = function(self, frame)
    if self.state.path then draw_document(self, frame) else draw_list(self, frame) end
    if frame.height > 4 then
      local _, footer = frame:cut_bottom(1)
      draw_footer(self, footer)
    end
  end,

  key = function(self, event)
    self:redraw()
    if self.cache.typing then return edit_search(self, event) end
    local key, count = event.key, self.cache.count
    self.cache.message = nil
    if self.cache.pending then
      key = self.cache.pending .. key
    elseif key:find("^%d$") and (key ~= "0" or count) then
      self.cache.count = math.min((count or 0) * 10 + tonumber(key), 99999)
      return
    elseif key == "g" then
      if not event.held then self.cache.pending = key end
      return
    end
    self.cache.count, self.cache.pending = nil, nil
    local name = KEYS[key]
    if name and not (event.held and ONCE[name]) then block.methods[name].run(self, { count = count }) end
  end,

  methods = {
    down = { title = "Down", description = "Scroll down one line, or select the next file.", run = function(self, args) move(self, args.count or 1) end },
    up = { title = "Up", description = "Scroll up one line, or select the previous file.", run = function(self, args) move(self, -(args.count or 1)) end },
    page_down = { title = "Page Down", description = "Move down one page.", run = function(self, args) move(self, page(self, 1) * (args.count or 1)) end },
    page_up = { title = "Page Up", description = "Move up one page.", run = function(self, args) move(self, -page(self, 1) * (args.count or 1)) end },
    half_page_down = { title = "Half Page Down", description = "Move down half a page.", run = function(self, args) move(self, args.count or page(self, 0.5)) end },
    half_page_up = { title = "Half Page Up", description = "Move up half a page.", run = function(self, args) move(self, -(args.count or page(self, 0.5))) end },
    top = { title = "Go to Start", description = "Go to the start, or to a line of the file.", run = function(self, args) go_to_line(self, args.count or 1) end },
    bottom = {
      title = "Go to End", description = "Go to the end, or to a line of the file.",
      run = function(self, args) if args.count then go_to_line(self, args.count) else move(self, 1000000) end end,
    },
    next_section = {
      title = "Next Section", description = "Go to the next heading.",
      run = function(self, args) if self.state.path then for _ = 1, args.count or 1 do next_heading(self, 1) end end end,
    },
    previous_section = {
      title = "Previous Section", description = "Go to the previous heading.",
      run = function(self, args) if self.state.path then for _ = 1, args.count or 1 do next_heading(self, -1) end end end,
    },
    search = { title = "Search", description = "Search down the page, or the list of files.", run = function(self) start_search(self, 1) end },
    search_back = { title = "Search Backward", description = "Search up the page, or the list of files.", run = function(self) start_search(self, -1) end },
    next_match = { title = "Next Match", description = "Go to the next match.", run = function(self, args) next_match(self, 1, args.count) end },
    previous_match = { title = "Previous Match", description = "Go to the previous match.", run = function(self, args) next_match(self, -1, args.count) end },
    open = {
      title = "Open", description = "Open the selected file, or follow the selected link.", keys = "enter",
      run = function(self, _, context)
        self.cache.message, self.cache.count, self.cache.pending = nil, nil, nil
        if self.cache.typing then return finish_search(self) end
        if self.state.path then return follow_link(self, context and context.client_id) end
        local file = (self.cache.files or {})[selected_index(self)]
        if file then show_file(self, file.path) end
      end,
    },
    list = {
      title = "Show Files", description = "Go back to the list of Markdown files.",
      run = function(self) if self.state.path then show_list(self) end end,
    },
    next_link = { title = "Next Link", description = "Select the next link.", run = function(self) if self.state.path then select_link(self, 1) end end },
    previous_link = { title = "Previous Link", description = "Select the previous link.", run = function(self) if self.state.path then select_link(self, -1) end end },
    cancel = { title = "Cancel", description = "Stop selecting a link and hide search matches.", run = function(self) self.cache.link, self.cache.marked = nil, false end },
    back = {
      title = "Back", description = "Go back to where you followed a link, or to the list of files.",
      run = function(self) if self.state.path then go_back(self) end end,
    },
    refresh = {
      title = "Refresh", description = "Read the file or folder again.",
      run = function(self) if self.state.path then load_file(self) else load_list(self) end end,
    },
    close = { title = "Close", description = "Close this pane.", run = function(self) self:close() end },
  },
}

rex.block_type(block)
