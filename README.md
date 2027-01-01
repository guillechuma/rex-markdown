# rex-markdown

A Markdown viewer block for [Rex](https://www.superlogical.com/rex), written in
Lua. It shows a Markdown file as formatted text in a pane, with Neovim-style
keys, search and links you can follow from the keyboard. It only reads files.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark.png">
    <img src="docs/light.png" width="420" alt="A Markdown page in a Rex pane, with headings, a callout, a list, a table and a checklist">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/search-dark.png">
    <img src="docs/search-light.png" width="420" alt="The same page with a search match highlighted and a match counter at the bottom">
  </picture>
</p>

## Install

Needs Rex 1.1.0-preview.4 or later on the machine that runs the block. Tested on
macOS and Linux. Lua blocks are experimental, so a Rex update may break it.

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
lists the folder in your settings. The page updates by itself when the file
changes.

## Use it with a coding agent

[`skills/rex-markdown`](skills/rex-markdown/SKILL.md) teaches an agent to open
the Markdown files it writes for you in a pane beside it. Link it into your
agent's skills folder:

```sh
mkdir -p ~/.claude/skills
ln -s ~/.config/rex/markdown/skills/rex-markdown ~/.claude/skills/rex-markdown
```

For Codex, use `~/.codex/skills` instead. The skill's command needs `jq`.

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

## Settings

All settings are optional. Put the ones you want to change in
`~/.config/rex/markdown_settings.lua`, next to your `init.lua` and outside this
repository, so that `git pull` never touches them:

```lua
return {
  folder = "~/notes",
  width = 80,
}
```

| Setting | What it does | Default |
|---|---|---|
| `folder` | Folder to list when you open the block without a path | `"~/Documents"` |
| `width` | Widest the text can get, in columns | `100` |
| `depth` | How many folders deep to look for files | `6` |
| `skip` | Names of folders to leave out, where `*` matches anything | `{ "node_modules", "target", "vendor", "dist", "build", "site-packages", ".*" }` |

Your `skip` replaces the default list, so repeat the names you still want to
leave out. `".*"` stands for hidden folders.

Changes apply to the next pane you open. If a setting seems to be ignored, look
for `markdown_settings.lua` in the Rex server's log.

## Good to know

- A table too wide for the pane is shown as one `column  value` list per row.
- Files over 5 MB are not shown, because formatting them takes a lot of memory.
- The file list shows the 20,000 newest files.

## Development

- `init.lua`: the block, its keys, search, links and drawing.
- `render.lua`: the Markdown parser and layout.
- `tests/run.sh`: runs the tests on a Rex server of its own. Needs `jq`.

## License

[MIT](LICENSE)
