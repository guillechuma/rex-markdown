# rex-markdown

A Markdown viewer block for [Rex](https://www.superlogical.com/rex), written in
Lua. It shows a Markdown file as formatted text in a pane, with Neovim-style
keys, search and links you can follow from the keyboard. It only reads files.

## Install

Needs Rex 1.1.0-preview.4 or later on the machine that runs the block. Lua
blocks are experimental, so a Rex update may break it.

1. Clone this repository into a folder named `markdown`. The name matters,
   because the code loads `markdown.render`.

   ```sh
   git clone https://github.com/guillechuma/rex-markdown.git ~/.config/rex/markdown
   ```

2. Add this line to `~/.config/rex/init.lua`:

   ```lua
   rex.plugin({ name = "com.guillechuma.markdown", module = "markdown" })
   ```

3. Load it:

   ```sh
   rex config check && rex config reload
   ```

To update, run `git pull` in the folder, then `rex config reload`. Close and
reopen panes that were already open.

## Open a file

```sh
rex block new com.guillechuma.markdown.viewer '{"path":"~/notes/plan.md"}'
```

Give it a folder to list the Markdown files inside, newest first. With `{}` it
lists `~/workspace`. The page updates by itself when the file changes.

From a script or a coding agent, this opens a file beside the current pane
without taking the focus:

```sh
rex block new --focus=false -b "$REX_BLOCK" com.guillechuma.markdown.viewer "{\"path\":\"$PWD/report.md\"}"
```

## Keys

| Keys | Action |
|---|---|
| `j` `k`, arrows, `ctrl+e` `ctrl+y` | Move by line |
| `d` `u`, `ctrl+d` `ctrl+u` | Move by half a page |
| `space` `b`, `ctrl+f` `ctrl+b` | Move by page |
| `gg` `G` | Go to the start or end |
| `5j`, `3]`, `63G` | Counts, and going to a line of the file |
| `]` `[` | Next or previous section |
| `/` `?` | Search down or up |
| `n` `N` | Next or previous match |
| `tab` `shift+tab` | Select the next or previous link |
| `enter` | Follow the link, or open the file in the list |
| `backspace`, `ctrl+o` | Go back |
| `esc` | Clear the link or the search highlights |
| `l` | List files |
| `r` | Refresh |
| `q` | Close |

Search is plain text. Capitals only matter when you type one.

## Files

- `init.lua`: the block, its keys, search, links and drawing. Settings such as
  the default folder and text width are at the top.
- `render.lua`: the Markdown parser and layout.

Files over 2 MB are not shown.
